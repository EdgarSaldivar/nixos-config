# Offline Seerr database continuity check

`compare.py` checks that every pre-migration user ID, media ID and request ID
remains in a post-migration SQLite database. For existing rows it also compares
`media.tmdbId` and each request's `requestedById`, `mediaId` and `type`.
Additional post-migration rows are allowed. Output contains only counts and a
pass/fail result; it never prints IDs, credentials or row values.

Use **independent, stopped, consistent copies** of the pre- and post-migration
database files. Neither copy may be in use by an application. This tool rejects
missing or corrupt schema, broken request references, symlinks, shared files,
and nonempty `-wal`, `-journal` or `-shm` sidecars. It opens each database in
SQLite immutable read-only mode and checks its digest before and after reading.
It cannot establish that a running writer was stopped or that a copy was taken
consistently; the operator must establish both before using it.

```sh
python3 -B hosts/nixos/minas-tirith/household/seerrai/continuity/compare.py \
  /path/to/stopped-before.db /path/to/stopped-after.db
python3 -B -m unittest discover \
  -s hosts/nixos/minas-tirith/household/seerrai/continuity -p 'test_*.py'
```

Exit status is 0 for preserved baseline, 1 for a detected loss or changed
association, and 2 for an unsafe or unreadable input. Keep the database copies
protected: they can contain credentials and personal data.
