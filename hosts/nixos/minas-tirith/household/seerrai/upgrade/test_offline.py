"""Offline tests for the synthetic harness; Docker is mocked or absent."""

from contextlib import closing
import importlib.util
import json
from pathlib import Path
import sqlite3
import unittest
from unittest.mock import patch

SPEC = importlib.util.spec_from_file_location("upgrade_run", Path(__file__).with_name("run.py"))
upgrade = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(upgrade)


SCHEMA = """
CREATE TABLE "user" (id INTEGER PRIMARY KEY, email TEXT NOT NULL,
 avatar TEXT NOT NULL, username TEXT NOT NULL, userType INTEGER NOT NULL, permissions INTEGER NOT NULL,
 createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL);
CREATE TABLE media (id INTEGER PRIMARY KEY, mediaType TEXT NOT NULL,
 tmdbId INTEGER NOT NULL, status INTEGER NOT NULL,
 createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL);
CREATE TABLE media_request (id INTEGER PRIMARY KEY, status INTEGER NOT NULL,
 type TEXT NOT NULL, is4k INTEGER NOT NULL, mediaId INTEGER NOT NULL,
 requestedById INTEGER NOT NULL, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL,
 FOREIGN KEY(mediaId) REFERENCES media(id),
 FOREIGN KEY(requestedById) REFERENCES "user"(id));
CREATE TABLE season_request (id INTEGER PRIMARY KEY, seasonNumber INTEGER NOT NULL,
 requestId INTEGER NOT NULL, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL,
 FOREIGN KEY(requestId) REFERENCES media_request(id));
"""


class UpgradeOfflineTests(unittest.TestCase):
    def test_synthetic_requests_and_ownership(self):
        with closing(sqlite3.connect(":memory:")) as db:
            db.execute("PRAGMA foreign_keys=ON")
            db.executescript(SCHEMA)
            upgrade.seed_db(db)
            rows = upgrade.fixture_rows_db(db)
            self.assertEqual([row[0] for row in rows],
                             [upgrade.FIXTURE["movie_request"], upgrade.FIXTURE["tv_request"]])
            self.assertTrue(all(row[3] == upgrade.FIXTURE["user"] for row in rows))
            self.assertEqual(db.execute("SELECT requestId FROM season_request").fetchone(),
                             (upgrade.FIXTURE["tv_request"],))

    def test_schema_mismatch_fails_closed(self):
        with closing(sqlite3.connect(":memory:")) as db:
            db.execute("CREATE TABLE media (id INTEGER PRIMARY KEY, extra TEXT NOT NULL)")
            with self.assertRaisesRegex(RuntimeError, "unmapped required columns"):
                upgrade.insert(db, "media", {"id": 1})

    def test_container_arguments_are_local_and_unprivileged(self):
        with patch.object(upgrade, "docker", return_value="container") as call:
            upgrade.start(Path("/var/run/docker.sock"), upgrade.build.OLD_IMAGE,
                          Path("/synthetic/old"), "fixture")
        args = call.call_args.args
        self.assertIn("--network", args)
        self.assertEqual(args[args.index("--network") + 1], "none")
        self.assertEqual(args[args.index("--pull") + 1], "never")
        self.assertEqual(args[args.index("--user") + 1], "1000:1000")
        self.assertEqual(args[args.index("--cap-drop") + 1], "ALL")
        self.assertNotIn("--publish", args)
        self.assertEqual(args[-2], upgrade.build.OLD_IMAGE)

    def test_remote_docker_context_is_ignored(self):
        with patch.dict(upgrade.os.environ,
                        {"DOCKER_CONTEXT": "remote", "DOCKER_HOST": "tcp://remote"}):
            self.assertNotIn("DOCKER_CONTEXT", upgrade.docker_env())
            self.assertNotIn("DOCKER_HOST", upgrade.docker_env())

    def test_enabled_backfill_is_rejected(self):
        data = upgrade.safe_settings.harden(
            {"main": {"mediaServerType": 4}, "plex": {}})
        data["backfill"]["enabled"] = True
        with patch.object(Path, "read_text", return_value=json.dumps(data)):
            with self.assertRaises(ValueError):
                upgrade.check_backfill(Path("/synthetic/config"))


if __name__ == "__main__":
    unittest.main()
