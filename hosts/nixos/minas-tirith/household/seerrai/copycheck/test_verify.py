"""Synthetic stopped-tree fixtures; no production files are opened."""

import contextlib
import io
import os
import shutil
import sqlite3
import stat
import tempfile
import unittest
from pathlib import Path

import verify


HERE = Path(__file__).resolve().parent


def _remove_tree(path):
    # Path-based cleanup works in the restricted worker sandbox; rmtree's
    # file-descriptor traversal does not.
    for child in path.iterdir():
        if stat.S_ISDIR(child.lstat().st_mode):
            _remove_tree(child)
        else:
            child.unlink()
    try:
        path.rmdir()
    except PermissionError:
        # Some restricted sandboxes permit file unlink but deny directory
        # removal. Any remaining fixture directories are empty.
        pass


class CopyCheckTests(unittest.TestCase):
    def setUp(self):
        base = Path(tempfile.mkdtemp(dir=os.environ.get("COPYCHECK_TEST_TMPDIR", HERE)))
        self.addCleanup(_remove_tree, base)
        self.base = base
        self.original = base / "original"
        self.clone = base / "clone"
        (self.original / "db").mkdir(parents=True)
        (self.original / "settings.json").write_text('{"synthetic":true}')
        (self.original / "other").mkdir()
        (self.original / "other" / "data").write_bytes(b"sample bytes")
        with contextlib.closing(sqlite3.connect(self.original / "db" / "db.sqlite3")) as db, db:
            db.execute("CREATE TABLE sample (value TEXT)")
            db.execute("INSERT INTO sample VALUES ('synthetic')")
        shutil.copytree(self.original, self.clone, copy_function=shutil.copy2)

    def test_matching_trees_and_read_only_database_check(self):
        db_path = self.original / "db" / "db.sqlite3"
        before = db_path.stat().st_mtime_ns
        verify.verify(self.original, self.clone)
        self.assertEqual(before, db_path.stat().st_mtime_ns)
        self.assertFalse((self.original / "db" / "db.sqlite3-wal").exists())
        self.assertFalse((self.clone / "db" / "db.sqlite3-wal").exists())

    def test_rotation_aliases_only_in_original(self):
        for tree in (self.original, self.clone):
            (tree / "logs").mkdir()
        for alias in ("seerr.log", "overseerr.log", ".machinelogs.json"):
            link = self.original / "logs" / alias
            target = link.stem + "-2026-12-31" + link.suffix
            link.symlink_to(target)
            verify.verify(self.original, self.clone)
            other = self.clone / "logs" / alias
            other.symlink_to(target)
            with self.assertRaises(verify.VerificationError):
                verify.verify(self.original, self.clone)
            other.unlink()
            link.unlink()
            link.symlink_to("../" + target)
            with self.assertRaises(verify.VerificationError):
                verify.verify(self.original, self.clone)
            link.unlink()

    def test_content_and_metadata_differences(self):
        target = self.clone / "other" / "data"
        target.write_bytes(b"different")
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.clone)
        target.write_bytes(b"sample bytes")
        target.chmod(0o600 if target.stat().st_mode & 0o777 != 0o600 else 0o640)
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.clone)

    def test_missing_required_files(self):
        for name in ("settings.json", "db/db.sqlite3"):
            with self.subTest(name=name):
                paths = (self.original / name, self.clone / name)
                contents = paths[0].read_bytes()
                for path in paths:
                    path.unlink()
                with self.assertRaises(verify.VerificationError):
                    verify.verify(self.original, self.clone)
                for path in paths:
                    path.write_bytes(contents)

    def test_refuses_links_special_files_and_overlap(self):
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.original)
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.original / "db")
        link = self.base / "root-link"
        link.symlink_to(self.original, target_is_directory=True)
        with self.assertRaises(verify.VerificationError):
            verify.verify(link, self.clone)
        (self.clone / "linked").symlink_to(self.clone / "settings.json")
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.clone)
        (self.clone / "linked").unlink()
        os.link(self.clone / "settings.json", self.clone / "linked")
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.clone)
        (self.clone / "linked").unlink()
        if hasattr(os, "mkfifo"):
            os.mkfifo(self.clone / "pipe")
            with self.assertRaises(verify.VerificationError):
                verify.verify(self.original, self.clone)

    def test_refuses_nonempty_wal_and_journal(self):
        for suffix in ("-wal", "-journal"):
            with self.subTest(suffix=suffix):
                for root in (self.original, self.clone):
                    (root / "db" / ("db.sqlite3" + suffix)).write_bytes(b"pending")
                with self.assertRaises(verify.VerificationError):
                    verify.verify(self.original, self.clone)
                for root in (self.original, self.clone):
                    (root / "db" / ("db.sqlite3" + suffix)).unlink()

    def test_refuses_corrupt_database(self):
        for root in (self.original, self.clone):
            (root / "db" / "db.sqlite3").write_bytes(b"not a database")
        with self.assertRaises(verify.VerificationError):
            verify.verify(self.original, self.clone)

    def test_cli_does_not_disclose_input_paths(self):
        secret_name = "private-test-path"
        path = self.base / secret_name
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            result = verify.main([str(path), str(self.clone)])
        self.assertEqual(result, 1)
        self.assertNotIn(secret_name, output.getvalue())


if __name__ == "__main__":
    unittest.main()
