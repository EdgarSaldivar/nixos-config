#!/usr/bin/env python3
"""Offline regression checks; no cluster, registry, credentials, or Nix."""
import copy
import unittest
from pathlib import Path

import build
import settings

HERE = Path(__file__).resolve().parent


class CandidateTests(unittest.TestCase):
    def test_pinned_source_and_candidate(self):
        candidate = build.render(build.SOURCE.read_bytes())
        self.assertEqual((HERE / "overseerr-candidate.yaml").read_text(), candidate)
        self.assertEqual(candidate.count("\n---\n"), 2)
        self.assertEqual(candidate.count("name: overseerr"), 3)  # Deployment, Service, container
        self.assertIn("name: overseer\n", candidate)
        self.assertIn("namespace: media", candidate)
        self.assertIn("app: overseerr", candidate)
        self.assertIn("hostPort: 5055", candidate)
        self.assertIn("type: Recreate", candidate)
        self.assertIn("replicas: 1", candidate)
        self.assertIn("command: [node, dist/index.js]", candidate)
        self.assertIn("type: Directory", candidate)
        self.assertEqual(candidate.count(build.NEW_IMAGE), 1)
        self.assertEqual(candidate.count(build.NEW_CONFIG), 2)  # header and mount
        self.assertNotIn(build.OLD_IMAGE, candidate)

    def test_refuses_changed_source(self):
        with self.assertRaisesRegex(ValueError, "source SHA256 differs"):
            build.render(build.SOURCE.read_bytes() + b"\n")


class SettingsTests(unittest.TestCase):
    def test_disables_unsafe_defaults_without_touching_consumers(self):
        original = {"plex": {"machineId": "kept"}, "radarr": [{"id": 1}],
                    "sonarr": [{"id": 2}], "maintainerr": [{"id": 3}],
                    "backfill": {"enabled": True, "autoApprove": {"enabled": True},
                                 "agent": {"autoRun": True, "instructions": "kept"},
                                 "replaceFailed": True}}
        before = copy.deepcopy(original)
        hardened = settings.harden(original)
        settings.verify(hardened)
        self.assertEqual(original, before)
        for key in ("plex", "radarr", "sonarr", "maintainerr"):
            self.assertEqual(hardened[key], original[key])
        self.assertEqual(hardened["backfill"]["agent"]["instructions"], "kept")
        self.assertEqual(hardened, settings.harden(hardened))
        with self.assertRaisesRegex(ValueError, "safe Backfill"):
            settings.verify(original)

    def test_refuses_malformed_state(self):
        for value in ({}, {"plex": {} , "backfill": []},
                      {"plex": {}, "backfill": {"autoApprove": True}}):
            with self.subTest(value=value), self.assertRaises(ValueError):
                settings.harden(value)


if __name__ == "__main__":
    unittest.main()
