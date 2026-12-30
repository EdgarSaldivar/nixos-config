# BookOrbit production manifest

`bookorbit.json` is a Kubernetes `List` manifest for the `bookorbit` namespace. It
uses the BookOrbit 3.14.0 and PostgreSQL 18/pgvector image digests validated by
the isolated Option A experiment at `b8511de8b396704cd17f27250ddb5bd469f18a42`.
The household catalog renders separate YAML documents for ownership tracking.
The first release includes the namespace and policies only. Enable the workload
and runtime keys together through `bookorbitEnabled` in the next release.

The app and database have separate single-writer workloads on `minas-tirith`.
Four independent `local-path-retain` claims hold PostgreSQL data, app state,
`/books/dock`, and the writable managed library at `/books/library`. Set up the
library inside `/books/library`; the dock is its sibling and must not be selected
as a library. There are no mounts of existing media, download clients, sources,
or automation. Services are cluster-only, and default-deny policy admits only
app-to-database traffic and app DNS. There is no public route. The internal
`APP_URL` and `CLIENT_URL` must be reviewed together with any later route.

Before enabling the workloads, supply a separately managed runtime Secret named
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
secret references, storage isolation, startup probes, and network edges without
cluster or registry access. It does not prove provisioning or live policy
enforcement.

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
   BookOrbit `/api/v1/health` probe before admitting users or changing a route.
