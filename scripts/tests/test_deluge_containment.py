"""Offline tests of the deployed ConfigMap scripts; stdlib only.

Run: python3 -m unittest discover -s scripts/tests -p test_deluge_containment.py
"""

import contextlib
import inspect
import io
from pathlib import Path
import subprocess
import sys
import textwrap
import types
import unittest
from unittest.mock import Mock, mock_open, patch


MANIFEST = Path(__file__).resolve().parents[2] / (
    "hosts/nixos/minas-tirith/manifests/vpn-deluge-vpn.yaml"
)


def script(name):
    # Extract literal ConfigMap blocks without requiring PyYAML or Deluge.
    lines = MANIFEST.read_text().splitlines()
    start = lines.index(f"  {name}: |") + 1
    end = start
    while end < len(lines) and (not lines[end] or lines[end].startswith("    ")):
        end += 1
    return textwrap.dedent("\n".join(lines[start:end])) + "\n"


def drive(value):
    """Resolve inlineCallbacks generators, including errors from nested calls."""
    if not inspect.isgenerator(value):
        return value
    result, error = None, None
    while True:
        try:
            yielded = value.throw(error) if error else value.send(result)
        except StopIteration as done:
            return done.value
        try:
            result, error = drive(yielded), None
        except Exception as exc:
            error = exc


def load_scripts():
    reactor = types.SimpleNamespace(stop=Mock(), run=Mock(), callWhenRunning=Mock())
    client = types.SimpleNamespace(connect=Mock(), disconnect=Mock())
    modules = {
        "twisted.internet": types.SimpleNamespace(reactor=reactor),
        "twisted.internet.defer": types.SimpleNamespace(inlineCallbacks=lambda f: f),
        "deluge.ui.client": types.SimpleNamespace(client=client),
    }
    setport = types.ModuleType("setport")
    containment = types.ModuleType("containment")
    with patch.dict(sys.modules, modules):
        exec(compile(script("setport.py"), "setport.py", "exec"), setport.__dict__)
    with patch.dict(sys.modules, {"setport": setport}):
        exec(compile(script("containment.py"), "containment.py", "exec"), containment.__dict__)
    return setport, containment, client, reactor


def torrent(**changes):
    status = {
        "label": "tv-sonarr", "state": "Downloading", "is_finished": False,
        "is_seed": False, "progress": 12.5, "total_remaining": 100,
        "num_files": 1, "private": False,
        "trackers": [{"url": "udp://tracker.opentrackr.org:1337/announce", "tier": 0}],
        "files": [{"index": 0, "path": "release/episode.EXE", "size": 120}],
    }
    status.update(changes)
    return status


class Core:
    """Only permitted API methods exist; singular pause requires a string ID."""

    def __init__(self, statuses, updates=(), failure=None):
        self.statuses = statuses
        self.updates = iter(updates)
        self.failure = failure
        self.calls = []
        self.paused = []

    def get_torrents_status(self, filters, keys):
        assert filters == {}
        assert keys == ["label", "state"]
        self.calls.append(("summary",))
        if self.failure == "summary":
            raise RuntimeError("udp://user:SECRET@private.test/SECRET?passkey=SECRET")
        return {tid: {k: v for k, v in s.items() if k in keys}
                for tid, s in self.statuses.items()}

    def get_torrent_status(self, tid, keys):
        self.calls.append(("status", tid, tuple(keys)))
        if self.failure == "status":
            raise RuntimeError("SECRET tracker URL")
        status = next(self.updates, self.statuses[tid])
        return {k: v for k, v in status.items() if k in keys}

    def pause_torrent(self, tid):
        assert isinstance(tid, str) and tid in self.statuses
        if self.failure == "pause":
            raise RuntimeError("SECRET tracker URL")
        self.paused.append(tid)
        self.statuses[tid]["state"] = "Paused"


class ContainmentTests(unittest.TestCase):
    def setUp(self):
        self.setport, self.tool, self.client, self.reactor = load_scripts()

    def run_pass(self, status, **kwargs):
        core = Core({"torrent-id": status}, **kwargs)
        drive(self.tool.contain(core))
        return core

    def test_pauses_both_labels_and_all_executable_files(self):
        for label in ("tv-sonarr", "radarr"):
            with self.subTest(label=label):
                core = self.run_pass(torrent(label=label, num_files=2, files=[
                    {"path": "folder/one.exe"}, {"path": "two.EXE"},
                ]))
                self.assertEqual(core.paused, ["torrent-id"])

    def test_screensaver_payloads_follow_executable_safeguards(self):
        for paths, expected in [
            (["show.S01E01.ScR"], True),
            (["folder/movie.scr", "setup.EXE"], True),
            (["episode.scr", "episode.mkv"], False),
            (["episode.scr.zip"], False),
            (["folder/.scr"], False),
        ]:
            with self.subTest(paths=paths):
                status = torrent(num_files=len(paths), files=[{"path": p} for p in paths])
                self.assertEqual(self.run_pass(status).paused, ["torrent-id"] if expected else [])
        for change in ({"private": True}, {"progress": 100}, {"is_seed": True},
                       {"trackers": []}, {"state": "Paused"}):
            with self.subTest(change=change):
                status = torrent(files=[{"path": "movie.scr"}], **change)
                self.assertEqual(self.run_pass(status).paused, [])

    def test_queued_torrent_is_contained_and_second_pass_is_idle(self):
        core = self.run_pass(torrent(state="Queued"))
        self.assertEqual(core.paused, ["torrent-id"])
        core.calls.clear()
        drive(self.tool.contain(core))
        self.assertEqual(core.calls, [("summary",)])
        self.assertEqual(core.paused, ["torrent-id"])

    def test_ineligible_rows_never_fetch_files(self):
        early = [
            {"label": v} for v in (None, "", "sonarr", "TV-SONARR", "other")
        ] + [
            {"state": v} for v in (None, "Seeding", "Paused", "Checking", "Error")
        ]
        late = [
            {"private": v} for v in (True, None, 0, "false")
        ] + [
            {"is_finished": True}, {"is_finished": None}, {"is_seed": True},
            {"num_files": 0}, {"num_files": True}, {"num_files": None},
            {"progress": 100}, {"progress": -1}, {"progress": float("nan")},
            {"progress": None}, {"progress": "10"}, {"total_remaining": 0},
            {"total_remaining": None}, {"trackers": []}, {"trackers": None},
        ]
        for change in early + late:
            with self.subTest(change=change):
                core = self.run_pass(torrent(**change))
                self.assertEqual(core.paused, [])
                expected = [("summary",)]
                if change in late:
                    expected.append(("status", "torrent-id", tuple(self.tool.KEYS)))
                self.assertEqual(core.calls, expected)
        for key in self.tool.KEYS:
            with self.subTest(missing=key):
                status = torrent()
                del status[key]
                core = self.run_pass(status)
                expected = [("summary",)]
                if key not in self.tool.SUMMARY_KEYS:
                    expected.append(("status", "torrent-id", tuple(self.tool.KEYS)))
                self.assertEqual(core.calls, expected)

    def test_tracker_allowlist_requires_every_exact_endpoint(self):
        public = torrent()["trackers"][0]["url"]
        rejected = [
            public + "?passkey=SECRET", public + "#SECRET", public + "/SECRET",
            public.replace("tracker.opentrackr.org", "tracker.opentrackr.org.evil.test"),
            public.replace("tracker.opentrackr.org", "SECRET@tracker.opentrackr.org"),
            public.replace("udp://", "https://"), "udp://private.test/announce",
            "", None, {}, [], " " + public, public + "\n",
        ]
        for url in rejected:
            with self.subTest(url=url):
                core = self.run_pass(torrent(trackers=[{"url": public}, {"url": url}]))
                self.assertEqual(core.calls, [
                    ("summary",), ("status", "torrent-id", tuple(self.tool.KEYS))])
        for malformed in ({}, "url", None):
            self.assertEqual(self.run_pass(torrent(trackers=[malformed])).paused, [])
        for url in self.tool.PUBLIC_TRACKERS:
            self.assertEqual(self.run_pass(torrent(trackers=[{"url": url}])).paused,
                             ["torrent-id"])

    def test_mixed_empty_partial_and_unknown_file_lists_are_untouched(self):
        for files in ([], None, {}, [{"path": "episode.mkv"}],
                      [{"path": "one.exe"}, {"path": "readme.txt"}],
                      [{"path": "one.exe"}, {"path": "episode.mkv"}],
                      [{"path": "one.exe"}, {}], [{"path": None}],
                      [{"path": "folder.exe/movie"}], [{"path": "one.exe.txt"}],
                      [{"path": "one.exe/"}], [{"path": ".exe"}]):
            with self.subTest(files=files):
                count = len(files) if isinstance(files, list) and files else 1
                self.assertEqual(self.run_pass(torrent(files=files, num_files=count)).paused, [])
        self.assertEqual(self.run_pass(torrent(num_files=2)).paused, [])

    def test_completion_or_policy_change_during_scan_cancels_pause(self):
        for change in ({"is_finished": True}, {"progress": 100}, {"private": True},
                       {"num_files": 2}, {"label": "other"}, {"trackers": []}):
            for phase in (0, 1, 2):
                with self.subTest(change=change, phase=phase):
                    updates = [torrent()] * phase + [torrent(**change)]
                    self.assertEqual(self.run_pass(torrent(), updates=updates).paused, [])

    def test_large_fleet_only_fetches_candidates_individually(self):
        statuses = {str(i): torrent(state="Seeding") for i in range(10000)}
        statuses["public"] = torrent()
        statuses["private"] = torrent(private=True)
        core = Core(statuses)
        drive(self.tool.contain(core))
        self.assertEqual(core.paused, ["public"])
        self.assertEqual(core.calls[0], ("summary",))
        self.assertEqual([call[1] for call in core.calls[1:]],
                         ["public", "public", "public", "private"])
        self.assertEqual(core.calls[1][2], tuple(self.tool.KEYS))
        self.assertNotIn("trackers", self.tool.SUMMARY_KEYS)
        self.assertNotIn("files", self.tool.SUMMARY_KEYS)

    def test_oversized_file_lists_fail_closed(self):
        too_many = self.tool.MAX_FILES + 1
        core = self.run_pass(torrent(num_files=too_many, files=[
            {"path": "one.exe"}] * too_many))
        self.assertEqual(core.calls, [
            ("summary",), ("status", "torrent-id", tuple(self.tool.KEYS))])
        self.assertEqual(core.paused, [])
        # A changing or malformed daemon reply cannot authorize a partial scan.
        core = self.run_pass(torrent(), updates=[torrent(), torrent(
            files=[{"path": "one.exe"}] * too_many)])
        self.assertEqual(core.paused, [])
        self.assertEqual(len(core.calls), 3)

    def test_many_completed_torrents_only_require_one_summary(self):
        core = Core({str(i): torrent(state="Seeding", is_finished=True)
                     for i in range(1000)})
        drive(self.tool.contain(core))
        self.assertEqual(core.calls, [("summary",)])
        self.assertEqual(core.paused, [])

    def test_existing_auth_helper_is_reused_without_starting_reactor(self):
        self.assertIs(self.tool.auth, self.setport.auth)
        self.reactor.run.assert_not_called()
        self.reactor.callWhenRunning.assert_not_called()
        with patch("builtins.open", mock_open(read_data="# comment\nlocalclient:secret:10\n")):
            self.assertEqual(self.tool.auth(), ("localclient", "secret"))

    def test_main_connects_and_disconnects(self):
        self.client.core = Core({"torrent-id": torrent()})
        self.tool.auth = lambda: ("localclient", "secret")
        drive(self.tool.main())
        self.client.connect.assert_called_once_with("127.0.0.1", 58846, "localclient", "secret")
        self.client.disconnect.assert_called_once_with()
        self.reactor.stop.assert_called_once_with()
        self.assertEqual(self.tool.rc, 0)

    def test_rpc_failures_are_redacted_and_return_failure(self):
        for failure in ("summary", "status", "pause", "connect", "auth"):
            with self.subTest(failure=failure):
                self.setUp()
                self.client.core = Core({"torrent-id": torrent()}, failure=failure)
                self.tool.auth = Mock(return_value=("localclient", "secret"))
                if failure in ("auth", "connect"):
                    target = self.tool.auth if failure == "auth" else self.client.connect
                    target.side_effect = RuntimeError("SECRET URL")
                output = io.StringIO()
                with contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
                    drive(self.tool.main())
                self.assertEqual(output.getvalue(), "")
                self.assertEqual(self.tool.rc, 1)
                self.client.disconnect.assert_called_once_with()
                self.reactor.stop.assert_called_once_with()

    def test_shell_syntax_and_independent_bounded_schedule(self):
        shell = script("portsync.sh")
        subprocess.run(["/bin/sh", "-n"], input=shell, text=True, check=True)
        self.assertIn("timeout -k 5s 60s python3 /scripts/containment.py >/dev/null 2>&1 &", shell)
        self.assertIn("sleep 120 &", shell)
        self.assertLess(shell.index("containment_pid=$!"), shell.index('port=$(cat'))
        self.assertIn("containment pass failed; retrying (details redacted)", shell)

    def test_waiting_containment_does_not_block_portsync(self):
        shell = script("portsync.sh").replace("/shared/.deluge-listen-endpoint", "/dev/null")
        # Bound both loops; fake tools never contact a daemon or touch /shared.
        shell = shell.replace("while :; do", "for tick in 1 2; do")
        stubs = r'''
        exec 3>&1
        synced=0
        cat() {
          case "$1" in
            "$PORTFILE") echo 12345 ;;
            "$MARKER") [ "$synced" -eq 0 ] || echo 12345@10.1.2.3 ;;
          esac
        }
        ip() { echo '1: tun0 inet 10.1.2.3/24 scope global tun0'; }
        sleep() { :; }
        python3() { echo portsync; synced=1; }
        timeout() {
          echo containment-start >&3
          /bin/sleep 0.2
          echo containment-end >&3
          return 1
        }
        '''
        result = subprocess.run(
            ["/bin/sh"], input=stubs + shell + '\nwait "$containment_pid"\n',
            text=True, capture_output=True, timeout=5, env={"PATH": "/usr/bin:/bin"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        events = result.stdout.splitlines()
        self.assertIn("containment-end", events, result.stdout + result.stderr)
        self.assertLess(events.index("portsync"), events.index("containment-end"))
        self.assertEqual(events.count("portsync"), 1)  # Unchanged endpoint skips sync.
        self.assertEqual(events.count("containment-start"), 2)  # Still runs again.
        self.assertEqual(result.stdout.count("details redacted"), 2)


if __name__ == "__main__":
    unittest.main()
