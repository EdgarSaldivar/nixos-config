"""Offline safety contract for the production BookOrbit manifest (stdlib only)."""

import json
from pathlib import Path
import unittest


MANIFEST = json.loads((Path(__file__).parent / "bookorbit.json").read_text())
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


class BookOrbitContract(unittest.TestCase):
    def test_object_inventory_and_private_exposure(self):
        self.assertEqual(MANIFEST["apiVersion"], "v1")
        self.assertEqual(MANIFEST["kind"], "List")
        self.assertEqual(len(OBJECTS), len(ITEMS), "duplicate object identities")
        self.assertEqual(set(OBJECTS), {
            ("Namespace", "bookorbit"),
            ("NetworkPolicy", "default-deny"),
            ("NetworkPolicy", "allow-dns"),
            ("NetworkPolicy", "allow-app-to-db"),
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
        self.assertEqual(env(app)["APP_URL"]["value"], "http://bookorbit.bookorbit.svc.cluster.local:3000")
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

    def test_only_dns_and_app_database_network_edges(self):
        policies = {name: obj("NetworkPolicy", name)["spec"] for name in
                    ("default-deny", "allow-dns", "allow-app-to-db", "allow-db-from-app")}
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
        self.assertEqual(policies["allow-db-from-app"], {
            "podSelector": db_selector, "policyTypes": ["Ingress"],
            "ingress": [{"from": [{"podSelector": app_selector}],
                         "ports": [{"protocol": "TCP", "port": 5432}]}]})


if __name__ == "__main__":
    unittest.main(verbosity=2)
