#!/usr/bin/env python3
"""Offline fixtures only; no privileged command or production data is accessed."""

import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tarfile
import tempfile
import unittest
from unittest.mock import patch

import backup as b


def container(namespace="bookorbit", pod="bookorbit-db-0", name="postgres"):
    return {"id": "exact-id", "state": "CONTAINER_RUNNING", "metadata": {"name": name},
            "labels": {"io.kubernetes.pod.namespace": namespace,
                       "io.kubernetes.pod.name": pod, "io.kubernetes.container.name": name}}


class BackupTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(dir=Path(__file__).parent)).absolute()
        self.addCleanup(self.cleanup, self.root)

    def cleanup(self, path):
        if path.is_symlink() or not path.is_dir():
            path.unlink()
        else:
            for child in path.iterdir():
                self.cleanup(child)
            # The managed worker sandbox permits fixture file removal but denies
            # rmdir. Opt in to retaining empty directories only in that environment.
            if os.environ.get("HOUSEHOLD_TEST_KEEP_DIRS") != "1":
                path.rmdir()

    def db(self, path):
        connection = sqlite3.connect(path)
        connection.execute("CREATE TABLE fixture (value TEXT)")
        connection.commit()
        return connection

    def test_exact_postgres_selection(self):
        good = container()
        self.assertEqual(b.postgres_container([container("other"), container(pod="bookorbit-db-1"),
                                              container(name="sidecar"), good]), "exact-id")
        stopped = {**good, "state": "CONTAINER_EXITED"}
        for candidates in ([], [stopped], [good, good], [container(pod="bookorbit-db-01")]):
            with self.assertRaises(b.BackupError):
                b.postgres_container(candidates)

    def test_mount_must_be_exact_and_mounted(self):
        good = [b"yes\n", str(b.MOUNT).encode() + b"\n", b"storage2/backup zfs\n"]
        with patch.object(b, "output", side_effect=good):
            b.guard_mount(self.root)
        for responses in ([b"no"], [b"yes", b"/wrong"],
                          [b"yes", str(b.MOUNT).encode(), b"storage2 zfs"],
                          [b"yes", str(b.MOUNT).encode(), b"storage2/backup ext4"]):
            with patch.object(b, "output", side_effect=responses), self.assertRaises(b.BackupError):
                b.guard_mount(self.root)

    def test_mount_failure_precedes_creation(self):
        target = self.root / "must-not-exist"
        with patch.object(b.os, "geteuid", return_value=0), patch.object(b, "DEST", target), \
                patch.object(b, "guard_mount", side_effect=b.BackupError("unmounted")), \
                self.assertRaises(b.BackupError):
            b.main()
        self.assertFalse(target.exists())

    def test_nonroot_fails_before_commands(self):
        with patch.object(b.os, "geteuid", return_value=501), patch.object(b, "output") as command, \
                self.assertRaises(b.BackupError):
            b.main()
        command.assert_not_called()

    def test_private_directory_and_symlink_guards(self):
        self.root.chmod(0o755)
        with self.assertRaises(b.BackupError):
            b.private_directory(self.root)
        link = self.root / "link"
        link.symlink_to(self.root, target_is_directory=True)
        with self.assertRaises(b.BackupError):
            b.real_path(link / "child")

    def test_claim_missing_ambiguous_and_link_rejected(self):
        with patch.object(b, "STORAGE", self.root):
            with self.assertRaises(b.BackupError):
                b.claim("bookorbit", "bookorbit-dock")
            first = self.root / "pvc-1_bookorbit_bookorbit-dock"
            first.mkdir()
            self.assertEqual(b.claim("bookorbit", "bookorbit-dock"), first)
            second = self.root / "pvc-2_bookorbit_bookorbit-dock"
            second.mkdir()
            with self.assertRaises(b.BackupError):
                b.claim("bookorbit", "bookorbit-dock")
            other = self.root / "other"
            other.mkdir()
            (other / first.name).symlink_to(self.root, target_is_directory=True)
            with patch.object(b, "STORAGE", other), self.assertRaises(b.BackupError):
                b.claim("bookorbit", "bookorbit-dock")

    def test_sqlite_capture_includes_committed_wal_not_uncommitted(self):
        source, target = self.root / "source.db", self.root / "copy.db"
        with b.closing(self.db(source)) as connection:
            connection.execute("PRAGMA journal_mode=WAL")
            connection.execute("INSERT INTO fixture VALUES ('committed')")
            connection.commit()
            connection.execute("INSERT INTO fixture VALUES ('uncommitted')")
            self.assertGreater(Path(str(source) + "-wal").stat().st_size, 0)
            b.sqlite_capture(source, target)
        with b.closing(sqlite3.connect(target.as_uri() + "?immutable=1", uri=True)) as copy:
            self.assertEqual(copy.execute("SELECT * FROM fixture").fetchall(), [("committed",)])
            self.assertEqual(copy.execute("PRAGMA integrity_check").fetchone(), ("ok",))
        self.assertFalse(Path(str(target) + "-wal").exists())

    def test_sqlite_missing_corrupt_and_link_fail(self):
        source = self.root / "source.db"
        for content in (None, b"", b"not sqlite", b"SQLite format 3\x00" + b"broken" * 100):
            if content is not None:
                source.write_bytes(content)
            with self.assertRaises((b.BackupError, OSError, sqlite3.DatabaseError)):
                b.sqlite_capture(source, self.root / "copy.db")
        source.unlink()
        source.symlink_to(self.root / "missing")
        with self.assertRaises(b.BackupError):
            b.sqlite_capture(source, self.root / "copy.db")

    def test_capture_both_databases_and_exact_dump_commands(self):
        pocket = self.root / "pocket"
        pocket.mkdir()
        for name in ("pocket-id.db", "francis.db"):
            self.db(pocket / name).close()
        work = self.root / "work"
        work.mkdir()
        calls = []

        def command(args, **kwargs):
            calls.append(args)
            if args[4] == "pg_dump":
                kwargs["stdout"].write(b"PGDMPfixture")
            else:
                self.assertEqual(os.read(kwargs["stdin"].fileno(), 32), b"PGDMPfixture")

        with patch.object(b, "output", return_value=json.dumps({"containers": [container()]}).encode()), \
                patch.object(b, "run", side_effect=command), patch.object(b, "claim", return_value=pocket):
            replacements, trees = b.capture(work)
        self.assertEqual(calls, [b.CRI + ["exec", "exact-id", "pg_dump", "-Fc", "-U", "bookorbit", "-d", "bookorbit"],
                                 b.CRI + ["exec", "-i", "exact-id", "pg_restore", "--file=/dev/null"]])
        self.assertEqual(len(replacements), 3)
        self.assertEqual(len(trees[-1][2]), 8)
        self.assertEqual([name for _, name, _ in trees], ["bookorbit/app-data", "bookorbit/dock",
                         "bookorbit/managed-library", "pocket-id/data"])

    def test_archive_exclusions_and_regular_files(self):
        (self.root / "uploads").mkdir()
        (self.root / "uploads" / "avatar").write_bytes(b"image")
        (self.root / "pgdata").mkdir()
        (self.root / "pgdata" / "raw").write_bytes(b"excluded")
        for name in ("pocket-id.db", "pocket-id.db-wal", "pocket-id.db-shm"):
            (self.root / name).write_bytes(b"excluded")
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w") as archive:
            b.add_tree(archive, self.root, "data", {"pocket-id.db", "pocket-id.db-wal", "pocket-id.db-shm"})
        stream.seek(0)
        with tarfile.open(fileobj=stream) as archive:
            self.assertEqual(archive.getnames(), ["data", "data/pgdata", "data/pgdata/raw", "data/uploads", "data/uploads/avatar"])
            self.assertEqual(archive.extractfile("data/uploads/avatar").read(), b"image")
        (self.root / "link").symlink_to(self.root / "uploads" / "avatar")
        with tarfile.open(fileobj=io.BytesIO(), mode="w") as archive, self.assertRaises(b.BackupError):
            b.add_tree(archive, self.root, "data")

    def test_atomic_publish_and_failure_preserve_previous(self):
        destination = self.root / "dest"
        destination.mkdir(mode=0o700)
        previous = destination / "old.tar.gz.age"
        previous.write_bytes(b"old")

        def encrypt(stream, *_):
            self.assertEqual(list(destination.glob("household-*.age")), [])
            stream.write(b"encrypted-fixture")

        with patch.object(b, "DEST", destination), patch.object(b, "capture", return_value=([], [])), \
                patch.object(b, "guard_mount"), patch.object(b, "encrypt", side_effect=encrypt):
            b.publish(self.root)
        published = list(destination.glob("household-*.age"))
        self.assertEqual(len(published), 1)
        self.assertEqual(published[0].read_bytes(), b"encrypted-fixture")
        self.assertEqual(published[0].stat().st_mode & 0o777, 0o600)
        for failure in ("capture", "encrypt", "guard_mount"):
            with patch.object(b, "DEST", destination), patch.object(b, "capture", return_value=([], [])), \
                    patch.object(b, "guard_mount"), patch.object(b, "encrypt", side_effect=lambda s, *_: s.write(b"partial")), \
                    patch.object(b, failure, side_effect=b.BackupError("fixture failure")), \
                    self.assertRaises(b.BackupError):
                b.publish(self.root)
            self.assertEqual(list(destination.glob("household-*.age")), published)
            self.assertEqual(list(destination.glob(".partial-*")), [])
            self.assertEqual(previous.read_bytes(), b"old")

    def test_recipients_match_repository_public_config(self):
        config = Path(__file__).resolve().parents[5] / ".sops.yaml"
        text = config.read_text()
        for label, recipient in zip(("admin_edgar", "host_pelargir"), b.RECIPIENTS):
            self.assertIn("&" + label + " " + recipient, text)

    def test_age_receives_both_recipients_and_failure_propagates(self):
        class Pipe(io.BytesIO):
            def close(self):
                self.saved = self.getvalue()
                super().close()

        class Process:
            def __init__(self, status):
                self.stdin = Pipe()
                self.status = status
                self.killed = False

            def __enter__(self):
                return self

            def __exit__(self, *_):
                pass

            def wait(self, **_):
                return self.status

            def kill(self):
                self.killed = True

        payload = self.root / "payload"
        payload.write_bytes(b"private-fixture")
        expected = ["age", "--recipient", b.RECIPIENTS[0], "--recipient", b.RECIPIENTS[1]]
        for status in (0, 1):
            process = Process(status)
            with patch.object(b.subprocess, "Popen", return_value=process) as spawn:
                if status:
                    with self.assertRaises(b.BackupError):
                        b.encrypt(io.BytesIO(), [(payload, "fixture")], [])
                    self.assertTrue(process.killed)
                else:
                    b.encrypt(io.BytesIO(), [(payload, "fixture")], [])
                self.assertEqual(spawn.call_args.args[0], expected)
                self.assertEqual(spawn.call_args.kwargs["stderr"], subprocess.DEVNULL)
            with tarfile.open(fileobj=io.BytesIO(process.stdin.saved), mode="r:gz") as archive:
                self.assertEqual(archive.extractfile("fixture").read(), b"private-fixture")

    def test_capture_rejects_missing_db_dump_and_restore_failures(self):
        pocket = self.root / "pocket"
        pocket.mkdir()

        def command(args, **kwargs):
            if "pg_dump" in args:
                kwargs["stdout"].write(b"PGDMPfixture")

        for failure in ("missing-db", "pg_dump", "pg_restore", "header"):
            work = self.root / failure
            work.mkdir()

            def failing_command(args, **kwargs):
                if failure in args:
                    raise subprocess.CalledProcessError(1, args)
                if failure != "header":
                    command(args, **kwargs)

            with patch.object(b, "output", return_value=json.dumps({"containers": [container()]}).encode()), \
                    patch.object(b, "run", side_effect=failing_command), \
                    patch.object(b, "claim", return_value=pocket), \
                    self.assertRaises((b.BackupError, subprocess.CalledProcessError)):
                b.capture(work)


if __name__ == "__main__":
    unittest.main()
