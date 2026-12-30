# Private household backup

The host configuration imports `./household/backup` into Minas. This standalone module
declares a root oneshot and daily persistent timer; it does not wire itself in.
Run offline tests with:

```sh
PYTHONDONTWRITEBYTECODE=1 python3 hosts/nixos/minas-tirith/household/backup/test_backup.py
```

In a managed sandbox that denies `rmdir`, set `HOUSEHOLD_TEST_KEEP_DIRS=1`;
fixture files are still removed, but empty test directories are retained.

The script requires the mounted ZFS dataset `storage2/backup`, creates only its
root-owned mode-0700 `household` directory, and publishes mode-0600
`household-<UTC>-<unique>.tar.gz.age` archives. Age uses the public `admin_edgar`
and `host_pelargir` recipients from `.sops.yaml`; no identity is needed for capture.
Recipient rotation must update this module's script as well. There is no pruning.
Incomplete `.partial-*` ciphertext from an uncatchable termination is never a
completed archive and is not automatically removed by subsequent runs.

Capture requires exactly one running `bookorbit/bookorbit-db-0` container named
`postgres` and exactly one local-path directory for each expected PVC. PostgreSQL
is dumped with `pg_dump -Fc -U bookorbit -d bookorbit`, then fed to `pg_restore
--file=/dev/null` in that same container. Pocket ID must have exactly two top-level `.db`
files, `francis.db` and `pocket-id.db`; both use Python's SQLite online backup API and
pass `integrity_check`. Missing/ambiguous inputs fail the whole run. Plaintext
database captures live only in the systemd runtime directory on tmpfs; allow
enough `/run` capacity for them. The service removes this directory after exit.

The decrypted tar contains `bookorbit/bookorbit.dump`, `bookorbit/app-data/`,
`bookorbit/dock/`, `bookorbit/managed-library/`, and `pocket-id/data/`. App files
stream directly into encryption. Live SQLite files and their WAL/SHM/journals are
replaced by the two consistent captures; PostgreSQL's raw claim is never read,
and same-named library folders are preserved. Symbolic links and special files fail capture.
App files retain source ownership in the tar; database captures are root-owned
and need the target application's ownership when restored. Detected file changes fail
the run, but this is not a transaction spanning the two SQLite databases,
PostgreSQL, and uploads/library files. A quiesced restore rehearsal remains
necessary. These combined archives are not the per-app manifest bundles accepted
directly by `scripts/household/recovery/verify.py`.

Preserve Pocket ID's encryption key independently through the existing secret
recovery process; it is not in this archive. This module neither changes existing
backup jobs nor establishes an off-host copy. Offline
tests use fixture data and mocked CRI/ZFS/age, not a host or production credentials.
