"""Synthetic, offline tests for stopped Seerr database continuity."""

from contextlib import closing, redirect_stdout
import io
import os
from pathlib import Path
import sqlite3
import tempfile
import unittest

import compare


SCHEMA = """
CREATE TABLE "user" (id INTEGER PRIMARY KEY);
CREATE TABLE media (id INTEGER PRIMARY KEY, tmdbId INTEGER NOT NULL);
CREATE TABLE media_request (
    id INTEGER PRIMARY KEY, requestedById INTEGER NOT NULL,
    mediaId INTEGER, type TEXT NOT NULL
);
"""


class ContinuityTest(unittest.TestCase):
    def setUp(self):
        self.before = self.make_file()
        self.after = self.make_file()
        for path in (self.before, self.after):
            with closing(sqlite3.connect(path)) as db:
                with db:
                    db.executescript(SCHEMA)
                    db.execute('INSERT INTO "user" VALUES (10)')
                    db.execute("INSERT INTO media VALUES (20, 30)")
                    db.execute("INSERT INTO media_request VALUES (40, 10, 20, 'movie')")

    def make_file(self):
        fd, name = tempfile.mkstemp(suffix=".db", dir=Path(__file__).parent)
        os.close(fd)
        path = Path(name)
        self.addCleanup(path.unlink, missing_ok=True)
        return path

    def run_cli(self):
        output = io.StringIO()
        with redirect_stdout(output):
            status = compare.main([str(self.before), str(self.after)])
        return status, output.getvalue()

    def test_preserved_and_added_rows(self):
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute('INSERT INTO "user" VALUES (11)')
            db.execute("INSERT INTO media VALUES (21, 31)")
            db.execute("INSERT INTO media_request VALUES (41, 11, 21, 'tv')")
        status, output = self.run_cli()
        self.assertEqual(status, 0)
        self.assertIn("PASS", output)
        self.assertNotIn("40", output)

    def test_lost_request_and_changed_ownership(self):
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute('INSERT INTO "user" VALUES (11)')
            db.execute("UPDATE media_request SET requestedById=11")
        status, output = self.run_cli()
        self.assertEqual(status, 1)
        self.assertIn("media_request: baseline=1 missing=0 changed=1", output)
        self.assertNotIn("11", output)
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("DELETE FROM media_request")
        status, output = self.run_cli()
        self.assertEqual(status, 1)
        self.assertIn("media_request: baseline=1 missing=1 changed=0", output)

    def test_changed_media_association_and_tmdb(self):
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("INSERT INTO media VALUES (21, 31)")
            db.execute("UPDATE media_request SET mediaId=21")
            db.execute("UPDATE media SET tmdbId=99 WHERE id=20")
        status, output = self.run_cli()
        self.assertEqual(status, 1)
        self.assertIn("media: baseline=1 missing=0 changed=1", output)
        self.assertIn("media_request: baseline=1 missing=0 changed=1", output)

    def test_missing_schema_and_corruption_fail_closed(self):
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("DROP TABLE media_request")
        self.assertEqual(self.run_cli()[0], 2)
        self.after.write_bytes(b"not sqlite")
        self.assertEqual(self.run_cli()[0], 2)

    def test_missing_user_media_and_changed_type(self):
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("UPDATE media_request SET type='tv'")
        self.assertIn("media_request: baseline=1 missing=0 changed=1", self.run_cli()[1])
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("DELETE FROM media_request")
            db.execute("DELETE FROM media")
            db.execute('DELETE FROM "user"')
        status, output = self.run_cli()
        self.assertEqual(status, 1)
        self.assertIn("user: baseline=1 missing=1 changed=0", output)
        self.assertIn("media: baseline=1 missing=1 changed=0", output)

    def test_broken_reference_and_null_fail_closed(self):
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("UPDATE media_request SET mediaId=999")
        self.assertEqual(self.run_cli()[0], 2)
        with closing(sqlite3.connect(self.after)) as db, db:
            db.execute("UPDATE media_request SET mediaId=NULL")
        self.assertEqual(self.run_cli()[0], 2)

    def test_nonempty_sidecars_fail_closed(self):
        for suffix in ("-wal", "-journal", "-shm"):
            sidecar = Path(str(self.after) + suffix)
            sidecar.write_bytes(b"pending")
            self.assertEqual(self.run_cli()[0], 2)
            sidecar.unlink()

    def test_same_file_and_symlink_fail_closed(self):
        self.assertRaises(compare.UnsafeSnapshot, compare.compare, self.before, self.before)
        self.after.unlink()
        self.after.symlink_to(self.before)
        self.assertEqual(self.run_cli()[0], 2)


if __name__ == "__main__":
    unittest.main()
