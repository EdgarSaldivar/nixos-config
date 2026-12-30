# BookOrbit production manifest

`bookorbit.json` is a Kubernetes `List` manifest for the `bookorbit` namespace. It
uses the BookOrbit 3.14.0 and PostgreSQL 18/pgvector image digests validated by
the isolated Option A experiment at `b8511de8b396704cd17f27250ddb5bd469f18a42`.
The household catalog renders separate YAML documents for ownership tracking.
The household release declares the workloads through `bookorbitEnabled`.

The app and database have separate single-writer workloads on `minas-tirith`.
Four independent `local-path-retain` claims hold PostgreSQL data, app state,
`/books/dock`, and the writable managed library at `/books/library`. Set up the
library inside `/books/library`; the dock is its sibling and must not be selected
as a library. There are no mounts of existing media, download clients, sources,
or automation. Services remain cluster-only. Default-deny policy admits app DNS,
app-to-database traffic, and ingress from only `app=traefik` Pods in the
`traefik` namespace to the BookOrbit app on TCP 3000. The HTTPS route for
`library.saldivar.io` uses BookOrbit's own login and an independent Traefik rate
limit of average 15, burst 80. It has no Basic Auth, injected identity headers,
or OIDC gate. Both `APP_URL` and `CLIENT_URL` use that public origin.

The workloads require a separately managed runtime Secret named
`bookorbit-runtime` in the `bookorbit` namespace with nonempty
`postgres-password`, `jwt-secret`, and `setup-bootstrap-token` keys. Keep values
out of git and the Nix store. Establish the namespace and default-deny policy
before starting workloads; a Kubernetes `List` does not make those steps atomic.
The app image entrypoint prepares `/data` and drops to UID/GID 1000. The init
container adjusts ownership only on the roots of the new dock and library
claims. It never walks or imports another library.

## Offline check

Run `python3 hosts/nixos/minas-tirith/household/bookorbit/test_contract.py`
from the repository root. This checks exact object inventory, image pins,
secret references, storage isolation, startup probes, network edges, route
declaration, and the setup-status acceptance rule without cluster or registry
access. It does not prove provisioning or live policy enforcement.

## Login publication and rollback

The sole local admin is provisioned separately, and live registration must stay
disabled. Before publishing the route, use a local port-forward to the BookOrbit
Service and inspect its `setup-status` response. From one terminal, run
`kubectl -n bookorbit port-forward svc/bookorbit 3000:3000`. From another,
at the repository root, run:

```sh
set -o pipefail
curl -fsS http://127.0.0.1:3000/api/v1/auth/setup-status | python3 hosts/nixos/minas-tirith/household/bookorbit/test_contract.py --check-setup-status
```

The check accepts only `needsSetup: false` and `allowRegistration: false`; stop
if either is true, missing, or the request fails. Confirm the app and database
health probes are passing. Do not use the public setup flow to create another
admin. Keep secret values out of command output and notes.

After the normal master-only deployment, check that
`https://library.saldivar.io` serves the BookOrbit login, sign in as the
provisioned admin, and repeat the `setup-status` check through the HTTPS origin:

```sh
set -o pipefail
curl -fsS https://library.saldivar.io/api/v1/auth/setup-status | python3 hosts/nixos/minas-tirith/household/bookorbit/test_contract.py --check-setup-status
```

Verify both flags remain false and that a signed-out visitor cannot register.
Do not treat an HTTP response alone as proof of a working admin login.

If publication or login fails, set `enabled = false;` on the `bookorbit` route
in `hosts/nixos/minas-tirith/traefik-routes/catalog.nix`, then use the normal reviewed, merged
`origin/master` deployment path. The route renderer writes `http: {}` to its
managed file, so disabling it removes public access even while the file remains.
Check that the public hostname no longer reaches BookOrbit, then diagnose via
the cluster-only Service. If returning to an internal-only origin, revert
`APP_URL` and `CLIENT_URL` together and remove the Traefik ingress policy in a
reviewed follow-up; preserve the database and retained claims.

## Backup and restore

1. Stop BookOrbit writes. Take a PostgreSQL 18 `pg_dump -Fc` of the `bookorbit`
   database and copy the app-state, dock, and managed-library claim contents to
   a separate backup destination. Record the image digests, dump checksum, file
   checksums, and the four PVC-to-PV mappings. Do not rely on a copy of PGDATA
   made while PostgreSQL is running.
2. Restore into four separate retained claims on `minas-tirith`. Use the same
   pgvector image and a fresh PostgreSQL cluster for `pg_restore`; restore the
   three file trees with UID/GID 1000 ownership. A deleted retained claim leaves
   its PV `Released` and requires deliberate rebinding or a new claim; never
   assume it will be adopted automatically.
3. Recreate `bookorbit-runtime` through the approved secret path. Verify the
   dump and file checksums, the `vector` extension, database readiness, and the
   BookOrbit `/api/v1/health` probe before admitting users or re-enabling the route.
