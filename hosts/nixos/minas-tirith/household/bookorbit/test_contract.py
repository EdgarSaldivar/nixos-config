"""Offline safety contract for the production BookOrbit manifest (stdlib only)."""

import json
from pathlib import Path
import sys
import unittest


MANIFEST = json.loads((Path(__file__).parent / "bookorbit.json").read_text())
ROUTE_CATALOG = (Path(__file__).parents[2] / "traefik-routes" / "catalog.nix").read_text()
ITEMS = MANIFEST["items"]
OBJECTS = {(item["kind"], item["metadata"]["name"]): item for item in ITEMS}
APP_IMAGE = "ghcr.io/bookorbit/bookorbit:3.14.0@sha256:7311c33f36776d505b85e865b7a79e34590bfc9bdba1c02e2b87ee817ea067e4"
DB_IMAGE = "pgvector/pgvector:pg18-trixie@sha256:63e9cea029fb69c2afb405eadc3e39e40d0619028d7745d203c04fd3352d3f2d"


def obj(kind, name):
    return OBJECTS[(kind, name)]


def pod(kind, name):
    return obj(kind, name)["spec"]["template"]["spec"]


def env(container):
    return {entry["name"]: entry for entry in container["env"]}


def setup_status_safe(status):
    return (isinstance(status, dict)
            and status.get("needsSetup") is False
            and status.get("allowRegistration") is False)


class BookOrbitContract(unittest.TestCase):
    def test_setup_status_requires_both_flags_false(self):
        self.assertTrue(setup_status_safe({"needsSetup": False, "allowRegistration": False}))
        for status in ({"needsSetup": True, "allowRegistration": False},
                       {"needsSetup": False, "allowRegistration": True},
                       {"needsSetup": False}, {"allowRegistration": False},
                       {"needsSetup": "false", "allowRegistration": False},
                       []):
            self.assertFalse(setup_status_safe(status))

    def test_object_inventory_and_private_exposure(self):
        self.assertEqual(MANIFEST["apiVersion"], "v1")
        self.assertEqual(MANIFEST["kind"], "List")
        self.assertEqual(len(OBJECTS), len(ITEMS), "duplicate object identities")
        self.assertEqual(set(OBJECTS), {
            ("Namespace", "bookorbit"),
            ("NetworkPolicy", "default-deny"),
            ("NetworkPolicy", "allow-dns"),
            ("NetworkPolicy", "allow-app-to-db"),
            ("NetworkPolicy", "allow-app-to-pocket-id-issuer"),
            ("NetworkPolicy", "allow-traefik-to-app"),
            ("NetworkPolicy", "allow-db-from-app"),
            ("PersistentVolumeClaim", "bookorbit-db-data"),
            ("PersistentVolumeClaim", "bookorbit-app-data"),
            ("PersistentVolumeClaim", "bookorbit-dock"),
            ("PersistentVolumeClaim", "bookorbit-managed-library"),
            ("Deployment", "bookorbit"),
            ("StatefulSet", "bookorbit-db"),
            ("Service", "bookorbit"),
            ("Service", "bookorbit-db"),
        })
        self.assertEqual(obj("Namespace", "bookorbit")["metadata"]["labels"],
                         {"pod-security.kubernetes.io/enforce": "baseline"})
        for item in ITEMS:
            if item["kind"] != "Namespace":
                self.assertEqual(item["metadata"]["namespace"], "bookorbit")
        serialized = json.dumps(MANIFEST).lower()
        for forbidden in ("pilot", "hostpath", "hostport", "nodeport", "loadbalancer",
                          "ingressroute", "audiobookshelf", "seerr", "deluge", "prowlarr",
                          "/storage/media", "download_client", "indexer"):
            self.assertNotIn(forbidden, serialized)
        for name in ("bookorbit", "bookorbit-db"):
            service = obj("Service", name)["spec"]
            self.assertEqual(service["type"], "ClusterIP")
            self.assertEqual(service["selector"], {"app": name})
        self.assertEqual(obj("Service", "bookorbit-db")["spec"]["clusterIP"], "None")
        self.assertLess(max(i for i, item in enumerate(ITEMS) if item["kind"] == "NetworkPolicy"),
                        min(i for i, item in enumerate(ITEMS) if item["kind"] in ("Deployment", "StatefulSet")))

    def test_retained_storage_and_separate_book_paths(self):
        sizes = {"bookorbit-db-data": "20Gi", "bookorbit-app-data": "10Gi",
                 "bookorbit-dock": "20Gi", "bookorbit-managed-library": "100Gi"}
        for name, size in sizes.items():
            claim = obj("PersistentVolumeClaim", name)["spec"]
            self.assertEqual(claim["storageClassName"], "local-path-retain")
            self.assertEqual(claim["accessModes"], ["ReadWriteOnce"])
            self.assertEqual(claim["resources"]["requests"]["storage"], size)
        app_pod = pod("Deployment", "bookorbit")
        app = app_pod["containers"][0]
        volumes = {v["name"]: v for v in app_pod["volumes"]}
        mounts = {m["name"]: m for m in app["volumeMounts"]}
        self.assertEqual({name: v["persistentVolumeClaim"]["claimName"] for name, v in volumes.items()
                          if "persistentVolumeClaim" in v},
                         {"app-data": "bookorbit-app-data", "dock": "bookorbit-dock",
                          "managed-library": "bookorbit-managed-library"})
        self.assertEqual({name: m["mountPath"] for name, m in mounts.items()},
                         {"app-data": "/data", "dock": "/books/dock",
                          "managed-library": "/books/library", "tmp": "/tmp"})
        self.assertEqual(volumes["tmp"]["emptyDir"]["medium"], "Memory")
        self.assertEqual([v["persistentVolumeClaim"]["claimName"] for v in pod("StatefulSet", "bookorbit-db")["volumes"]],
                         ["bookorbit-db-data"])
        app_env = env(app)
        self.assertEqual(app_env["BOOK_DOCK_PATH"]["value"], "/books/dock")
        self.assertEqual(app_env["LIBRARY_BROWSE_ROOT"]["value"], "/books/library")
        self.assertEqual(app_env["APP_DATA_PATH"]["value"], "/data")
        init = app_pod["initContainers"]
        self.assertEqual(len(init), 1)
        self.assertEqual(init[0]["image"], APP_IMAGE)
        self.assertEqual({m["mountPath"] for m in init[0]["volumeMounts"]},
                         {"/books/dock", "/books/library"})
        self.assertEqual(init[0]["args"],
                         ["chown 1000:1000 /books/dock /books/library && chmod 0770 /books/dock /books/library"])

    def test_pins_startup_and_runtime_secret(self):
        app_workload = obj("Deployment", "bookorbit")["spec"]
        db_workload = obj("StatefulSet", "bookorbit-db")["spec"]
        self.assertEqual(app_workload["replicas"], 1)
        self.assertEqual(app_workload["strategy"], {"type": "Recreate"})
        self.assertEqual(db_workload["replicas"], 1)
        self.assertEqual(db_workload["serviceName"], "bookorbit-db")
        for kind, name, image in (("Deployment", "bookorbit", APP_IMAGE),
                                  ("StatefulSet", "bookorbit-db", DB_IMAGE)):
            spec = pod(kind, name)
            self.assertEqual(spec["nodeSelector"], {"kubernetes.io/hostname": "minas-tirith"})
            self.assertFalse(spec["enableServiceLinks"])
            self.assertFalse(spec["automountServiceAccountToken"])
            self.assertEqual(spec["securityContext"]["seccompProfile"]["type"], "RuntimeDefault")
            container = spec["containers"][0]
            self.assertEqual(container["image"], image)
            self.assertRegex(image, r"^.+:[^@]+@sha256:[a-f0-9]{64}$")
            for probe in ("startupProbe", "readinessProbe", "livenessProbe"):
                self.assertIn("exec", container[probe])
        app = pod("Deployment", "bookorbit")["containers"][0]
        db = pod("StatefulSet", "bookorbit-db")["containers"][0]
        self.assertIn("/api/v1/health", json.dumps(app["startupProbe"]))
        self.assertIn("pg_isready -U bookorbit -d bookorbit", json.dumps(db["startupProbe"]))
        self.assertEqual(env(app)["BOOKORBIT_FIX_PERMISSIONS"]["value"], "true")
        self.assertEqual(env(app)["DATABASE_URL"]["value"], "")
        self.assertEqual(env(app)["POSTGRES_HOST"]["value"], "bookorbit-db.bookorbit.svc.cluster.local")
        self.assertEqual(env(app)["APP_URL"]["value"], "https://library.saldivar.io")
        self.assertEqual(env(app)["CLIENT_URL"]["value"], "https://library.saldivar.io")
        self.assertEqual(app_workload["template"]["spec"]["hostAliases"],
                         [{"ip": "10.43.0.42", "hostnames": ["id.saldivar.io"]}])
        self.assertNotIn("hostAliases", pod("StatefulSet", "bookorbit-db"))
        self.assertEqual([entry for entry in app["env"] if entry["name"] == "OIDC_ALLOW_LOCAL_ISSUERS"],
                         [{"name": "OIDC_ALLOW_LOCAL_ISSUERS", "value": "true"}])
        self.assertNotIn("NODE_TLS_REJECT_UNAUTHORIZED", env(app))
        self.assertEqual(env(db)["PGDATA"]["value"], "/var/lib/postgresql/data/pgdata")
        self.assertEqual(pod("StatefulSet", "bookorbit-db")["terminationGracePeriodSeconds"], 120)
        self.assertFalse(app["securityContext"]["allowPrivilegeEscalation"])
        self.assertTrue(app["securityContext"]["readOnlyRootFilesystem"])
        self.assertEqual(app["securityContext"]["capabilities"]["drop"], ["ALL"])
        self.assertFalse(db["securityContext"]["allowPrivilegeEscalation"])
        self.assertEqual(db["securityContext"]["capabilities"], app["securityContext"]["capabilities"])
        for container, expected in ((app, {"POSTGRES_PASSWORD": "postgres-password",
                                           "JWT_SECRET": "jwt-secret",
                                           "SETUP_BOOTSTRAP_TOKEN": "setup-bootstrap-token"}),
                                    (db, {"POSTGRES_PASSWORD": "postgres-password"})):
            for name, key in expected.items():
                self.assertEqual(env(container)[name],
                                 {"name": name, "valueFrom": {"secretKeyRef":
                                  {"name": "bookorbit-runtime", "key": key}}})

    def test_only_dns_database_issuer_and_traefik_network_edges(self):
        policies = {name: obj("NetworkPolicy", name)["spec"] for name in
                    ("default-deny", "allow-dns", "allow-app-to-db",
                     "allow-app-to-pocket-id-issuer", "allow-traefik-to-app",
                     "allow-db-from-app")}
        self.assertEqual(policies["default-deny"],
                         {"podSelector": {}, "policyTypes": ["Ingress", "Egress"],
                          "ingress": [], "egress": []})
        self.assertEqual(policies["allow-dns"], {
            "podSelector": {"matchLabels": {"app": "bookorbit"}}, "policyTypes": ["Egress"],
            "egress": [{"to": [{"namespaceSelector": {"matchLabels":
                         {"kubernetes.io/metadata.name": "kube-system"}},
                         "podSelector": {"matchLabels": {"k8s-app": "kube-dns"}}}],
                        "ports": [{"protocol": "UDP", "port": 53},
                                  {"protocol": "TCP", "port": 53}]}]})
        app_selector = {"matchLabels": {"app": "bookorbit"}}
        db_selector = {"matchLabels": {"app": "bookorbit-db"}}
        self.assertEqual(policies["allow-app-to-db"], {
            "podSelector": app_selector, "policyTypes": ["Egress"],
            "egress": [{"to": [{"podSelector": db_selector}],
                        "ports": [{"protocol": "TCP", "port": 5432}]}]})
        self.assertEqual(policies["allow-app-to-pocket-id-issuer"], {
            "podSelector": app_selector, "policyTypes": ["Egress"],
            "egress": [{"to": [{"namespaceSelector": {"matchLabels":
                         {"kubernetes.io/metadata.name": "pocket-id"}},
                         "podSelector": {"matchLabels": {"app": "bookorbit-issuer"}}}],
                        "ports": [{"protocol": "TCP", "port": 8443}]}]})
        self.assertEqual(policies["allow-traefik-to-app"], {
            "podSelector": app_selector, "policyTypes": ["Ingress"],
            "ingress": [{"from": [{"namespaceSelector": {"matchLabels":
                          {"kubernetes.io/metadata.name": "traefik"}},
                          "podSelector": {"matchLabels": {"app": "traefik"}}}],
                         "ports": [{"protocol": "TCP", "port": 3000}]}]})
        self.assertEqual(policies["allow-db-from-app"], {
            "podSelector": db_selector, "policyTypes": ["Ingress"],
            "ingress": [{"from": [{"podSelector": app_selector}],
                         "ports": [{"protocol": "TCP", "port": 5432}]}]})

    def test_public_route_uses_native_login_and_independent_limit(self):
        route = ROUTE_CATALOG.split("    bookorbit = {", 1)[1].split("\n    };", 1)[0]
        self.assertIn('hosts = [ "library.saldivar.io" ];', route)
        self.assertIn('namespace = "bookorbit";', route)
        self.assertIn("port = 3000;", route)
        self.assertIn('middlewares = [ "bookorbit-login-limit@file" ];', route)
        self.assertIn("dynamic.middlewares.bookorbit-login-limit.rateLimit = {", route)
        self.assertIn("average = 15;", route)
        self.assertIn("burst = 80;", route)
        self.assertNotIn("basic-auth", route.lower())
        self.assertNotIn("headers", route.lower())
        self.assertNotIn('"bookorbit"', ROUTE_CATALOG.split("  routes = {", 1)[0])


if __name__ == "__main__":
    if sys.argv[1:] == ["--check-setup-status"]:
        try:
            status = json.load(sys.stdin)
        except json.JSONDecodeError:
            status = None
        if not setup_status_safe(status):
            print("BookOrbit setup-status is unsafe or unavailable", file=sys.stderr)
            sys.exit(1)
        print("BookOrbit setup-status: setup and registration disabled")
    else:
        unittest.main(verbosity=2)
