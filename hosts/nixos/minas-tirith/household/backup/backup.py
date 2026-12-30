#!/usr/bin/env python3
"""Minas-only capture. No credentials, cluster API, retention or restore actions."""

from contextlib import closing, contextmanager
from datetime import datetime, timezone
import fcntl
import json
import os
from pathlib import Path
import sqlite3
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import uuid


# Public recipients from .sops.yaml at bf97f3687c0c30455fe8d6fee209664267cdfbe5.
RECIPIENTS = (
    "age1qtxuvlluxvar044vafgq0nj60lmp7lrwt87enl90gl8ssse8acds8zprzk",  # admin_edgar
    "age1n9zjjqs4ny07n4x79k9d8jg2za4f5cfmmuh760juffm8pamk2q2spdax3l",  # host_pelargir
)
MOUNT = Path("/storage2/backup")
DEST = MOUNT / "household"
RUNTIME = Path("/run/household-backup")
STORAGE = Path("/var/lib/rancher/k3s/storage")
CRI = ["k3s", "crictl"]


class BackupError(Exception):
    pass


def require(condition, message):
    if not condition:
        raise BackupError(message)


def run(args, **kwargs):
    # Never journal database output, container environments or sensitive filenames.
    return subprocess.run(args, check=True, stderr=subprocess.DEVNULL,
                          timeout=3600, **kwargs)


def output(args):
    return run(args, stdout=subprocess.PIPE, stdin=subprocess.DEVNULL).stdout


def real_path(path):
    require(path.is_absolute(), "absolute path required")
    for part in [*reversed(path.parents), path]:
        require(not part.is_symlink(), "symlink refused")
    return path


def private_directory(path):
    real_path(path)
    info = path.stat()
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == 0
            and stat.S_IMODE(info.st_mode) == 0o700, "private directory required")


def guard_mount(path):
    real_path(path)
    require(output(["zfs", "get", "-H", "-o", "value", "mounted", "storage2/backup"])
            .strip() == b"yes", "backup dataset not mounted")
    require(output(["zfs", "get", "-H", "-o", "value", "mountpoint", "storage2/backup"])
            .strip() == str(MOUNT).encode(), "unexpected dataset mountpoint")
    require(output(["findmnt", "-n", "-o", "SOURCE,FSTYPE", "--target", str(path)])
            .split() == [b"storage2/backup", b"zfs"], "wrong backup filesystem")


def postgres_container(containers):
    matches = []
    for item in containers:
        labels = item.get("labels", {})
        if (labels.get("io.kubernetes.pod.namespace") == "bookorbit"
                and labels.get("io.kubernetes.pod.name") == "bookorbit-db-0"
                and labels.get("io.kubernetes.container.name") == "postgres"
                and item.get("metadata", {}).get("name") == "postgres"
                and item.get("state") == "CONTAINER_RUNNING"):
            matches.append(item["id"])
    require(len(matches) == 1 and bool(matches[0]), "expected exactly one BookOrbit postgres")
    return matches[0]


def claim(namespace, name):
    matches = list(STORAGE.glob(f"pvc-*_{namespace}_{name}"))
    require(len(matches) == 1, "missing or ambiguous household claim")
    path = real_path(matches[0])
    require(path.is_dir(), "claim is not a directory")
    return path


def sqlite_capture(source, destination):
    real_path(source)
    require(stat.S_ISREG(source.stat().st_mode), "SQLite source must be a regular file")
    with source.open("rb") as stream:
        require(stream.read(16) == b"SQLite format 3\x00", "SQLite header missing")
    deadline = time.monotonic() + 300

    def progress(*_):
        require(time.monotonic() < deadline, "SQLite capture timed out")

    # mode=ro includes committed WAL data; immutable would silently miss it.
    with closing(sqlite3.connect(source.as_uri() + "?mode=ro", uri=True)) as src:
        with closing(sqlite3.connect(destination)) as dst:
            src.backup(dst, pages=256, progress=progress, sleep=0.1)
            require(dst.execute("PRAGMA integrity_check").fetchall() == [("ok",)],
                    "SQLite integrity check failed")
            dst.execute("PRAGMA journal_mode=DELETE").fetchall()


def capture(work):
    cid = postgres_container(json.loads(output(CRI + ["ps", "-o", "json"]))["containers"])
    dump = work / "bookorbit.dump"
    with dump.open("xb") as stream:
        run(CRI + ["exec", cid, "pg_dump", "-Fc", "-U", "bookorbit", "-d", "bookorbit"],
            stdin=subprocess.DEVNULL, stdout=stream)
    # pg_restore inherits the OS offset. Buffered seek can leave it past the header.
    with dump.open("rb", buffering=0) as stream:
        require(stream.read(5) == b"PGDMP", "invalid PostgreSQL dump")
        stream.seek(0)
        run(CRI + ["exec", "-i", cid, "pg_restore", "--file=/dev/null"],
            stdin=stream, stdout=subprocess.DEVNULL)
    pocket = claim("pocket-id", "pocket-id-data")
    # The v3 data directory holds two DBs. Discover names, but never accept a
    # missing second DB, extra DB, link, or an empty SQLite file as a backup.
    databases = sorted(pocket.glob("*.db"))
    require({db.name for db in databases} == {"pocket-id.db", "francis.db"},
            "expected both Pocket ID databases")
    replacements = [(dump, "bookorbit/bookorbit.dump")]
    excluded = set()
    for db in databases:
        target = work / db.name
        sqlite_capture(db, target)
        replacements.append((target, "pocket-id/data/" + db.name))
        excluded.update(db.name + suffix for suffix in ("", "-wal", "-shm", "-journal"))
    trees = [(claim("bookorbit", "bookorbit-" + name), "bookorbit/" + name, set())
             for name in ("app-data", "dock", "managed-library")]
    trees.append((pocket, "pocket-id/data", excluded))
    return replacements, trees


def add_tree(archive, path, name, excluded=frozenset(), relative=""):
    if relative in excluded:
        return
    real_path(path)
    info = path.lstat()
    if stat.S_ISDIR(info.st_mode):
        children = sorted(path.iterdir())
        archive.addfile(archive.gettarinfo(str(path), arcname=name))
        for child in children:
            rel = relative + "/" + child.name if relative else child.name
            add_tree(archive, child, name + "/" + child.name, excluded, rel)
        require(sorted(path.iterdir()) == children, "source directory changed during capture")
    else:
        require(stat.S_ISREG(info.st_mode), "special source file refused")
        with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), "rb") as stream:
            before = os.fstat(stream.fileno())
            require((before.st_dev, before.st_ino) == (info.st_dev, info.st_ino),
                    "source replaced during capture")
            archive.addfile(archive.gettarinfo(arcname=name, fileobj=stream), stream)
            after = os.fstat(stream.fileno())
            require((before.st_size, before.st_mtime_ns, before.st_ctime_ns)
                    == (after.st_size, after.st_mtime_ns, after.st_ctime_ns),
                    "source file changed during capture")


def encrypt(stream, replacements, trees):
    args = ["age"]
    for recipient in RECIPIENTS:
        args += ["--recipient", recipient]
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=stream,
                          stderr=subprocess.DEVNULL) as process:
        try:
            with tarfile.open(fileobj=process.stdin, mode="w|gz", dereference=True) as archive:
                for path, name in replacements:
                    add_tree(archive, path, name)
                for path, name, excluded in trees:
                    add_tree(archive, path, name, excluded)
            process.stdin.close()
            require(process.wait(timeout=300) == 0, "age encryption failed")
        except BaseException:
            process.kill()
            process.wait()
            raise


def publish(work):
    replacements, trees = capture(work)
    fd, partial = tempfile.mkstemp(prefix=".partial-", dir=DEST)
    try:
        with os.fdopen(fd, "wb") as stream:
            encrypt(stream, replacements, trees)
            stream.flush()
            require(stream.tell() > 0, "empty encrypted archive")
            os.fsync(stream.fileno())
        guard_mount(DEST)
        name = datetime.now(timezone.utc).strftime("household-%Y%m%dT%H%M%SZ-")
        final = DEST / (name + uuid.uuid4().hex + ".tar.gz.age")
        # Same-filesystem link publishes atomically and can never overwrite a run.
        os.link(partial, final)
        with closing_fd(os.open(DEST, os.O_RDONLY | os.O_DIRECTORY)) as directory:
            os.fsync(directory)
    finally:
        os.unlink(partial)


@contextmanager
def closing_fd(fd):
    try:
        yield fd
    finally:
        os.close(fd)


def main():
    require(os.geteuid() == 0, "root required")
    os.umask(0o077)
    guard_mount(MOUNT)  # Before mkdir: never silently fill the root filesystem.
    info = MOUNT.stat()
    require(info.st_uid == 0 and not info.st_mode & 0o022, "unsafe backup mount permissions")
    DEST.mkdir(mode=0o700, exist_ok=True)
    private_directory(DEST)
    guard_mount(DEST)
    private_directory(RUNTIME)
    require(output(["findmnt", "-n", "-o", "FSTYPE", "--target", str(RUNTIME)])
            .strip() == b"tmpfs", "plaintext staging requires tmpfs")
    with closing_fd(os.open(DEST / ".lock", os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)) as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        with tempfile.TemporaryDirectory(prefix="capture-", dir=RUNTIME) as work:
            publish(Path(work))
    print("Household encrypted backup completed")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        # Exception text may contain private paths or command output.
        print("Household backup FAILED; no successful completion recorded", file=sys.stderr)
        sys.exit(1)
