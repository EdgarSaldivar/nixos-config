#!/usr/bin/env python3
"""Read-only comparison of two stopped Seerr configuration trees."""

import os
import re
import sqlite3
import stat
import sys
from contextlib import closing
from pathlib import Path


class VerificationError(Exception):
    """A failed check; messages never contain input names or data."""


def _root(path):
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode):
        raise VerificationError("unsafe tree")
    return path.resolve(strict=True), info


def _rotation_alias(name, entry):
    if name.parent != Path("logs") or name.name not in {
        "seerr.log", "overseerr.log", ".machinelogs.json",
    }:
        return False
    pattern = re.escape(name.stem) + r"-[0-9]{4}-[0-9]{2}-[0-9]{2}" + re.escape(name.suffix)
    return re.fullmatch(pattern, os.readlink(entry.path)) is not None


def _inventory(root, root_info, *, original=False):
    items = {Path("."): (root_info, None)}
    pending = [(root, Path("."))]
    while pending:
        directory, relative = pending.pop()
        with os.scandir(directory) as entries:
            for entry in entries:
                name = relative / entry.name
                info = entry.stat(follow_symlinks=False)
                if original and stat.S_ISLNK(info.st_mode) and _rotation_alias(name, entry):
                    continue
                if stat.S_ISDIR(info.st_mode):
                    items[name] = (info, None)
                    pending.append((Path(entry.path), name))
                elif stat.S_ISREG(info.st_mode) and info.st_nlink == 1:
                    items[name] = (info, Path(entry.path))
                else:
                    raise VerificationError("unsafe tree")
    return items


def _same_file(left, right):
    with left.open("rb") as first, right.open("rb") as second:
        while True:
            a = first.read(1024 * 1024)
            b = second.read(1024 * 1024)
            if a != b:
                return False
            if not a:
                return True


def _check_db(root, items):
    database = Path("db/db.sqlite3")
    if Path("settings.json") not in items or Path("db") not in items:
        raise VerificationError("required files missing")
    if database not in items or items[database][1] is None:
        raise VerificationError("required files missing")
    if items[Path("settings.json")][1] is None or items[Path("db")][1] is not None:
        raise VerificationError("required files missing")

    # immutable=1 prevents SQLite from creating sidecars. It also ignores a WAL,
    # so a nonempty WAL must be rejected before opening the database.
    for suffix in ("-wal", "-journal"):
        sidecar = Path("db/db.sqlite3" + suffix)
        if sidecar in items and items[sidecar][0].st_size:
            raise VerificationError("uncheckpointed database")

    db_path = root / database
    with db_path.open("rb") as stream:
        if stream.read(16) != b"SQLite format 3\x00":
            raise VerificationError("database integrity failed")
    uri = db_path.as_uri() + "?mode=ro&immutable=1"
    with closing(sqlite3.connect(uri, uri=True)) as connection:
        result = connection.execute("PRAGMA integrity_check").fetchall()
    if result != [("ok",)]:
        raise VerificationError("database integrity failed")


def verify(original, clone):
    """Raise VerificationError unless two stopped, independent trees match."""
    first_root, first_info = _root(Path(original))
    second_root, second_info = _root(Path(clone))
    if (first_root == second_root or first_root in second_root.parents
            or second_root in first_root.parents
            or (first_info.st_dev, first_info.st_ino) ==
            (second_info.st_dev, second_info.st_ino)):
        raise VerificationError("overlapping trees")

    first = _inventory(first_root, first_info, original=True)
    second = _inventory(second_root, second_info)
    if first.keys() != second.keys():
        raise VerificationError("trees differ")
    for name in first:
        a, a_path = first[name]
        b, b_path = second[name]
        if ((a_path is None) != (b_path is None)
                or (a.st_uid, a.st_gid, stat.S_IMODE(a.st_mode)) !=
                (b.st_uid, b.st_gid, stat.S_IMODE(b.st_mode))):
            raise VerificationError("trees differ")
        if a_path is not None:
            if (a.st_size != b.st_size
                    or (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)
                    or not _same_file(a_path, b_path)):
                raise VerificationError("trees differ")

    _check_db(first_root, first)
    _check_db(second_root, second)


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 2:
        print("Usage: verify.py ORIGINAL CLONE", file=sys.stderr)
        return 2
    try:
        verify(args[0], args[1])
    except Exception:
        # Never print an OS/SQLite exception: it may contain paths or content.
        print("FAIL: copy verification failed")
        return 1
    print("PASS: stopped files match excluding source log aliases and both databases pass integrity_check")
    return 0


if __name__ == "__main__":
    sys.exit(main())
