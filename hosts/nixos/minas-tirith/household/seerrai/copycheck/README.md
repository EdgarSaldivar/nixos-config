# Stopped Seerr copy check

Run only after both config trees are stopped and cannot be changed by a Pod or
other writer. Run before hardening the clone's `settings.json`; this tool expects
the trees to be identical. It reads both trees and does not contact a host or
service.

```sh
python3 -B verify.py ORIGINAL CLONE
python3 -B -m unittest discover -s . -p 'test_*.py'
```

Run these commands from this directory. `ORIGINAL` and `CLONE` are the two tree
paths. Success exits 0; a failed check exits 1; wrong arguments exit 2. Output
contains only a generic result, with no input paths, filenames, or file content.

The verifier compares every directory and file, including contents, UID, GID and
mode. It rejects symlinks, hardlinks, special files and overlapping roots. Both
trees must contain regular `settings.json` and `db/db.sqlite3` files. SQLite
`integrity_check` runs on each database using a read-only immutable connection.
Because immutable SQLite ignores WAL content, a nonempty `db.sqlite3-wal` is a
failure; a nonempty rollback journal is also a failure. Preserve all sidecars and stop for an approved recovery procedure if either exists.
The verifier does not certify application compatibility or safe hardened settings.
