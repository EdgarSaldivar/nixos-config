#!/usr/bin/env python3
"""Compare two stopped Seerr SQLite snapshots without printing their contents."""

import argparse
import hashlib
from contextlib import closing
from pathlib import Path
import sqlite3
import stat
import sys


FIELDS = {
    "user": ("id",),
    "media": ("id", "tmdbId"),
    "media_request": ("id", "requestedById", "mediaId", "type"),
}


class UnsafeSnapshot(Exception):
    pass


def _regular_file(path):
    if path.is_symlink():
        raise UnsafeSnapshot("unsafe file or sidecar")
    try:
        info = path.stat()
    except OSError as exc:
        raise UnsafeSnapshot("missing or unreadable database") from exc
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
        raise UnsafeSnapshot("unsafe file or sidecar")
    return info


def _fingerprint(path):
    info = _regular_file(path)
    for suffix in ("-wal", "-journal", "-shm"):
        sidecar = Path(str(path) + suffix)
        if sidecar.is_symlink():
            raise UnsafeSnapshot("unsafe file or sidecar")
        if sidecar.exists():
            side_info = _regular_file(sidecar)
            if side_info.st_size:
                raise UnsafeSnapshot("nonempty SQLite sidecar")
    digest = hashlib.sha256()
    try:
        with path.open("rb") as stream:
            if stream.read(16) != b"SQLite format 3\x00":
                raise UnsafeSnapshot("invalid SQLite database")
            stream.seek(0)
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
    except OSError as exc:
        raise UnsafeSnapshot("unreadable database") from exc
    return (info.st_dev, info.st_ino, info.st_size, digest.digest())


def _read_snapshot(path):
    before = _fingerprint(path)
    rows = {}
    try:
        # immutable prevents SQLite from creating sidecars. It is safe only for
        # stopped, independently copied snapshots, as documented in README.md.
        with closing(sqlite3.connect(path.absolute().as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
            db.execute("PRAGMA query_only = ON")
            if db.execute("PRAGMA integrity_check").fetchone() != ("ok",):
                raise UnsafeSnapshot("SQLite integrity check failed")
            for table, fields in FIELDS.items():
                kind = db.execute("SELECT type FROM sqlite_master WHERE name = ?", (table,)).fetchone()
                if kind != ("table",):
                    raise UnsafeSnapshot("missing required schema")
                columns = {row[1] for row in db.execute(f'PRAGMA table_info("{table}")')}
                if not set(fields) <= columns:
                    raise UnsafeSnapshot("missing required schema")
                selected = ", ".join(f'"{field}"' for field in fields)
                found = {}
                for values in db.execute(f'SELECT {selected} FROM "{table}"'):
                    if any(value is None for value in values):
                        raise UnsafeSnapshot("null required field")
                    key = values[0]
                    if key in found:
                        raise UnsafeSnapshot("duplicate ID")
                    found[key] = values[1:]
                rows[table] = found
    except sqlite3.Error as exc:
        raise UnsafeSnapshot("invalid or unreadable SQLite database") from exc
    if _fingerprint(path) != before:
        raise UnsafeSnapshot("database changed during comparison")
    for owner, media_id, _kind in rows["media_request"].values():
        if owner not in rows["user"] or media_id not in rows["media"]:
            raise UnsafeSnapshot("broken request association")
    return rows, before


def compare(before_path, after_path):
    before, before_file = _read_snapshot(before_path)
    after, after_file = _read_snapshot(after_path)
    if before_file[:2] == after_file[:2]:
        raise UnsafeSnapshot("inputs refer to the same file")
    result = {}
    for table in FIELDS:
        old, new = before[table], after[table]
        result[table] = (len(old), len(old.keys() - new.keys()),
                         sum(new[key] != values for key, values in old.items() if key in new))
    # Check both inputs once more after the full comparison.
    if _fingerprint(before_path) != before_file or _fingerprint(after_path) != after_file:
        raise UnsafeSnapshot("database changed during comparison")
    return result


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path, help="stopped pre-migration SQLite copy")
    parser.add_argument("after", type=Path, help="stopped post-migration SQLite copy")
    args = parser.parse_args(argv)
    try:
        result = compare(args.before, args.after)
    except UnsafeSnapshot as exc:
        print(f"INVALID: {exc}")
        return 2
    for table, (total, missing, changed) in result.items():
        print(f"{table}: baseline={total} missing={missing} changed={changed}")
    passed = all(not missing and not changed for _, missing, changed in result.values())
    print("PASS: baseline continuity preserved" if passed else "FAIL: baseline continuity lost")
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
