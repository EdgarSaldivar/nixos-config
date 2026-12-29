"""Offline boundary fixtures, not native libtorrent I/O emulation.

Run: python3 -B -m unittest discover -s scripts/tests -p test_payload_restore.py
Set DELUGE_CORE_SOURCE to cached, unpatched pinned sources to enable their check.
No network, daemon, tracker, or private torrent state is used.
"""
import ast
import asyncio
import copy
import hashlib
import os
from pathlib import Path
import pickle
import sys
import textwrap
import types
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from deluge_payload import install, policy

ROOT = Path(__file__).resolve().parents[2]
PUBLIC = "udp://tracker.opentrackr.org:1337/announce"
FLAGS = types.SimpleNamespace(paused=1, auto_managed=2)


def blob(path):
    return (ROOT / path).read_text()


class Info:
    def __init__(self, paths=("release/movie.EXE",), private=False, trackers=(PUBLIC,)):
        self.paths, self.private, self.urls = paths, private, trackers

    def priv(self):
        return self.private

    def trackers(self):
        return [types.SimpleNamespace(url=url) for url in self.urls]

    def num_files(self):
        return len(self.paths)

    def files(self):
        return self

    def file_path(self, index):
        return self.paths[index]

    def file_size(self, index):
        return 100

    def name(self):
        return "release"


def state(**changes):
    values = dict(is_finished=False, paused=False, auto_managed=True,
                  trackers=[{"url": PUBLIC, "tier": 0}], torrent_id="synthetic-id",
                  label="radarr", file_priorities=[1], owner="synthetic-owner")
    values.update(changes)
    return types.SimpleNamespace(**values)


class Session:
    def add_torrent(self, params):
        return types.SimpleNamespace(params=copy.deepcopy(params),
                                     paused=bool(params["flags"] & FLAGS.paused),
                                     managed=bool(params["flags"] & FLAGS.auto_managed),
                                     resume_calls=0)

    async_add_torrent = add_torrent


class Torrent:
    def __init__(self, handle, options, state=None):
        self.handle, self.options = handle, options
        self.is_finished = state.is_finished if state else False
        self.torrent_id = state.torrent_id if state else "new-id"
        self.set_auto_managed(options.get("auto_managed", True))
        if not options.get("add_paused"):
            self.resume()

    def set_auto_managed(self, auto_managed):
        self.options["auto_managed"] = auto_managed
        self.handle.managed = auto_managed

    def pause(self):
        self.handle.paused = True

    def resume(self):
        self.handle.resume_calls += 1
        self.handle.paused = False
        self.set_auto_managed(self.options["auto_managed"])
        return True


# A boundary fixture, deliberately NOT represented as upstream source.
MANAGER = '''from deluge.core.torrent import Torrent
from deluge.error import AddTorrentError

class TorrentManager:
    def __init__(self, session):
        self.session = session
        self.torrents = {}
        self.events = []

    def _build_torrent_options(self, options):
        return dict(options or {})

    def add(self, torrent_info=None, options=None, state=None, resume_data=None):
        options = self._build_torrent_options(options)
        params = {"ti": torrent_info, "flags": 2 | 64, "resume_data": resume_data}
        handle = self.session.add_torrent(params)
        torrent = Torrent(handle, options, state=state)
        self.torrents[torrent.torrent_id] = torrent
        self.events.append(("TorrentAddedEvent", torrent.torrent_id))
        return torrent

    async def add_async(self, torrent_info=None, options=None, state=None, resume_data=None):
        options = self._build_torrent_options(options)
        params = {"ti": torrent_info, "flags": 2 | 64, "resume_data": resume_data}
        handle = self.session.async_add_torrent(params)
        torrent = Torrent(handle, options, state=state)
        self.torrents[torrent.torrent_id] = torrent
        self.events.append(("TorrentAddedEvent", torrent.torrent_id))
        return torrent
'''


class NativeRestoreTests(unittest.TestCase):
    def test_resume_data_cannot_reenable_transfer(self):
        try:
            import libtorrent as lt
        except ImportError:
            self.skipTest("native libtorrent binding unavailable")
        import tempfile
        import time

        info = lt.torrent_info(lt.bencode({b"info": {
            b"name": b"test.scr", b"piece length": 16384,
            b"pieces": b"x" * 20, b"length": 100,
        }}))
        with tempfile.TemporaryDirectory() as path:
            for asynchronous in (False, True):
                session = lt.session(dict(
                    enable_dht=False, enable_lsd=False, enable_upnp=False,
                    enable_natpmp=False, listen_interfaces="127.0.0.1:0",
                    outgoing_interfaces="127.0.0.1",
                ))
                saved = lt.add_torrent_params()
                saved.ti = info
                saved.save_path = path
                saved.info_hash = info.info_hash()
                saved.flags = lt.torrent_flags.auto_managed
                raw = lt.write_resume_data_buf(saved)
                params = dict(ti=info, save_path=path, resume_data=raw,
                              flags=lt.torrent_flags.paused)
                add = session.async_add_torrent if asynchronous else session.add_torrent
                policy.guarded_restore_add(add, params, state(), {})
                deadline = time.monotonic() + 5
                while not session.get_torrents() and time.monotonic() < deadline:
                    session.wait_for_alert(100)
                    session.pop_alerts()
                handle, = session.get_torrents()
                self.assertTrue(handle.status().paused)
                self.assertFalse(handle.status().auto_managed)
                self.assertEqual(lt.bdecode(raw)[b"paused"], 0)
                session.remove_torrent(handle)


class RestoreTests(unittest.TestCase):
    def setUp(self):
        modules = patch.dict(sys.modules, {
            "deluge.core.payload_policy": policy,
            "deluge.core.torrent": types.SimpleNamespace(Torrent=Torrent),
            "deluge.error": types.SimpleNamespace(AddTorrentError=ValueError),
            "libtorrent": types.SimpleNamespace(torrent_flags=FLAGS, bdecode=lambda raw: {b"pieces": raw}, bencode=lambda data: data),
        })
        modules.start()
        self.addCleanup(modules.stop)
        namespace = {}
        exec(compile(install.patch_manager(MANAGER), "boundary-fixture", "exec"), namespace)
        self.manager = namespace["TorrentManager"](Session())

    def add(self, info=None, saved=None, method="add"):
        value = getattr(self.manager, method)(
            torrent_info=Info() if info is None else info,
            options={"auto_managed": True, "add_paused": False},
            state=state() if saved is None else saved,
            resume_data=b"synthetic-resume-bytes",
        )
        return asyncio.run(value) if method == "add_async" else value

    def test_paused_at_native_boundary_and_resume_cannot_undo_it(self):
        for method in ("add", "add_async"):
            saved = state()
            torrent = self.add(saved=saved, method=method)
            handle = torrent.handle
            self.assertEqual(handle.params["flags"], 1 | 64)
            self.assertNotIn("paused", handle.params)
            self.assertNotIn("auto_managed", handle.params)
            self.assertEqual(handle.params["resume_data"], {b"pieces": b"synthetic-resume-bytes", b"paused": 1, b"auto_managed": 0})
            for _ in range(3):
                torrent.set_auto_managed(True)
                self.assertFalse(torrent.resume())
                self.assertTrue(handle.paused)
                self.assertFalse(handle.managed)
            self.assertEqual(handle.resume_calls, 0)
            self.assertTrue(saved.paused)
            self.assertFalse(saved.auto_managed)

    def test_identity_labels_events_and_other_state_are_preserved(self):
        for label in ("radarr", "tv-sonarr", "", "custom"):
            saved = state(label=label)
            before = copy.deepcopy(vars(saved))
            torrent = self.add(saved=saved)
            self.assertIs(self.manager.torrents[before["torrent_id"]], torrent)
            self.assertIsInstance(torrent, Torrent)
            self.assertEqual(self.manager.events[-1], ("TorrentAddedEvent", before["torrent_id"]))
            for name in ("torrent_id", "trackers", "label", "owner", "file_priorities", "is_finished"):
                self.assertEqual(getattr(saved, name), before[name])

    def test_persisted_fields_reestablish_guard_without_marker(self):
        original = state()
        self.add(saved=original)
        # Model the normal writer selecting known fields rather than relying on
        # arbitrary transient Python attributes being serialized.
        persisted = {k: v for k, v in vars(original).items() if not k.startswith("_")}
        restored = types.SimpleNamespace(**pickle.loads(pickle.dumps(persisted)))
        self.assertFalse(hasattr(restored, "_payload_restore_blocked"))
        torrent = self.add(saved=restored)
        self.assertFalse(torrent.resume())
        self.assertTrue(torrent.handle.paused)
        self.assertFalse(torrent.handle.managed)
        self.assertEqual(torrent.torrent_id, original.torrent_id)

    def test_finished_private_unknown_and_mixed_are_unchanged(self):
        cases = [(Info(), state(is_finished=True)), (Info(private=True), state()),
                 (Info(private=None), state()), (Info(private=0), state()),
                 (Info(), state(is_finished=None)), (Info(), state(trackers=[])),
                 (Info(paths=("movie.exe", "readme.txt")), state()),
                 (Info(paths=("book.epub",)), state()), (Info(paths=("film.mkv",)), state())]
        for info, saved in cases:
            before = copy.deepcopy(vars(saved))
            torrent = self.add(info, saved)
            self.assertIs(type(torrent), Torrent)
            self.assertEqual(vars(saved), before)
            self.assertTrue(torrent.resume())
            self.assertTrue(torrent.handle.managed)
            self.assertEqual(torrent.handle.params["flags"], 2 | 64)

    def test_missing_metadata_is_not_public(self):
        saved = state()
        self.assertEqual(policy.restore_reason(None, saved), "unknown-metadata")
        torrent = self.manager.add(torrent_info=None, state=saved)
        self.assertIs(type(torrent), Torrent)
        self.assertFalse(hasattr(saved, "_payload_restore_blocked"))
        for paths in ((), [None], [".exe"], ["folder/.scr"], ["file.exe.txt"], ["file.exe/"]):
            self.assertNotEqual(policy.restore_reason(Info(paths), state()), "public-incomplete-executable")

    def test_missing_flags_and_bad_resume_stay_paused(self):
        for decoded in (None, [], {b"trackers": 1}, RuntimeError("synthetic")):
            saved = state()
            params = {"ti": Info(), "resume_data": b"bad"}
            with patch.object(sys.modules["libtorrent"], "bdecode", side_effect=[decoded]):
                with self.assertLogs(policy.__name__, level="WARNING"):
                    handle = policy.guarded_restore_add(Session().add_torrent, params, saved, {})
            self.assertTrue(handle.paused)
            self.assertFalse(handle.managed)
            self.assertTrue(saved.paused)
            self.assertNotIn("resume_data", handle.params)

    def test_unknown_resume_endpoint_excludes_hold(self):
        for endpoint in (b"udp://unknown.invalid", b"udp://unknown/\xff", 1):
            with self.subTest(endpoint=endpoint):
                saved = state()
                params = {"ti": Info(), "resume_data": b"original", "flags": FLAGS.auto_managed}
                with patch.object(sys.modules["libtorrent"], "bdecode",
                                  return_value={b"trackers": [[endpoint]]}):
                    handle = policy.guarded_restore_add(Session().add_torrent, params, saved, {})
                self.assertFalse(handle.paused)
                self.assertEqual(handle.params["resume_data"], b"original")
                self.assertFalse(saved.paused)

    def test_exact_endpoint_set_matches_authoritative_containment(self):
        manifest = blob("hosts/nixos/minas-tirith/manifests/vpn-deluge-vpn.yaml")
        start = manifest.index("    PUBLIC_TRACKERS = frozenset({")
        end = manifest.index("    })", start) + len("    })")
        namespace = {}
        exec(textwrap.dedent(manifest[start:end]), namespace)
        self.assertEqual(policy.PUBLIC_TRACKERS, namespace["PUBLIC_TRACKERS"])
        for urls in ([u] for u in policy.PUBLIC_TRACKERS):
            self.assertEqual(policy.restore_reason(Info(trackers=urls),
                             state(trackers=[{"url": u} for u in urls])), "public-incomplete-executable")
        urls = list(policy.PUBLIC_TRACKERS)
        self.assertEqual(policy.restore_reason(Info(trackers=urls),
                         state(trackers=[{"url": u} for u in urls])), "public-incomplete-executable")

    def test_26_unknown_endpoints_and_mixed_trackers_stay_unchanged(self):
        for url in [f"udp://unknown-{i}.invalid:80/announce" for i in range(26)]:
            for persisted, metadata in (([url], [PUBLIC]), ([PUBLIC, url], [PUBLIC]),
                                        ([PUBLIC], [url]), ([PUBLIC], [PUBLIC, url])):
                saved = state(trackers=[{"url": u} for u in persisted])
                before = copy.deepcopy(vars(saved))
                torrent = self.add(Info(trackers=metadata), saved)
                self.assertIs(type(torrent), Torrent)
                self.assertEqual(vars(saved), before)

    def test_url_variants_credentials_and_malformed_trackers_are_unknown(self):
        urls = [PUBLIC + "?passkey=SYNTHETIC_SECRET", PUBLIC + "#SYNTHETIC_SECRET",
                PUBLIC + "/extra", PUBLIC.replace("udp:", "https:"),
                PUBLIC.replace("tracker.", "user:SYNTHETIC_SECRET@tracker."),
                PUBLIC.replace(".org:", ".org.evil.invalid:"), PUBLIC.upper(),
                " " + PUBLIC, PUBLIC + "\n", None, 1, ""]
        for url in urls:
            for saved in (state(trackers=[{"url": url}]), state(trackers=[{"url": PUBLIC}, {"url": url}])):
                self.assertEqual(policy.restore_reason(Info(), saved), "unknown-trackers")
        for trackers in (None, [], {}, [None], [{}], [PUBLIC]):
            self.assertEqual(policy.restore_reason(Info(), state(trackers=trackers)), "unknown-trackers")

    def test_executable_only_definition_and_file_bound(self):
        for paths, expected in [(("movie.exe",), True), (("folder/movie.SCR", "setup.EXE"), True),
                                (("movie.scr", "subtitle.srt"), False), (("movie.msi",), False),
                                (("dir.exe/film.mkv",), False), (("movie.exe.zip",), False),
                                (("movie.exe",) * 512, True), (("movie.exe",) * 513, False)]:
            self.assertEqual(policy.restore_reason(Info(paths), state()) == "public-incomplete-executable", expected)

    def test_diagnostics_are_fixed_and_redacted(self):
        class BrokenInfo(Info):
            def priv(self):
                raise RuntimeError("SYNTHETIC_SECRET private tracker URL")

        with self.assertLogs(policy.__name__, level="INFO") as captured:
            self.add(BrokenInfo())
            self.add(Info(trackers=(PUBLIC + "?passkey=SYNTHETIC_SECRET",)))
            self.add().resume()
        self.assertEqual([record.getMessage() for record in captured.records], [
            "Payload restore: unknown-metadata", "Payload restore: unknown-trackers",
            "Payload restore: public-incomplete-executable", "Payload resume: public-incomplete-executable"])
        for sensitive in ("SYNTHETIC_SECRET", "synthetic-id", "movie.EXE", "udp://"):
            self.assertNotIn(sensitive, "\n".join(captured.output))

    def test_new_add_guards_still_reject_and_benign_adds_work(self):
        for method in ("add", "add_async"):
            for info in (None, Info(), Info(paths=("movie.mkv", "setup.scr"))):
                with self.assertRaises(ValueError):
                    result = getattr(self.manager, method)(torrent_info=info)
                    if method == "add_async":
                        asyncio.run(result)
            result = getattr(self.manager, method)(torrent_info=Info(paths=("film.mkv",)))
            if method == "add_async":
                result = asyncio.run(result)
            self.assertIs(type(result), Torrent)

    def test_unfamiliar_native_boundary_fails_installation(self):
        for source in (MANAGER.replace("self.session.add_torrent(params)", "self.session.add_torrent(params=params)"),
                       MANAGER.replace("state=None, resume_data=None", "saved=None, resume_data=None")):
            with self.assertRaisesRegex(install.InstallationError, "unfamiliar restore"):
                install.patch_manager(source)

    def test_books_manifest_does_not_install_policy(self):
        manifest = blob("hosts/nixos/minas-tirith/manifests/vpn-deluge-books.yaml")
        self.assertNotIn("@payloadInstaller@", manifest)
        self.assertNotIn("/scripts/install.py", manifest)

    @unittest.skipUnless(os.environ.get("DELUGE_CORE_SOURCE"), "pinned Deluge source not available offline")
    def test_available_pinned_source(self):
        root = Path(os.environ["DELUGE_CORE_SOURCE"])
        for filename, expected in install.EXPECTED_HASHES.items():
            original = (root / filename).read_bytes()
            self.assertEqual(hashlib.sha256(original).hexdigest(), expected)
            patcher = install.patch_manager if filename == "torrentmanager.py" else install.patch_core
            patched = patcher(original.decode())
            compile(patched, filename, "exec")
            if filename == "torrentmanager.py":
                calls = [n for n in ast.walk(ast.parse(patched)) if isinstance(n, ast.Call)]
                for name in ("guarded_restore_add", "restored_torrent"):
                    self.assertTrue(any(isinstance(c.func, ast.Name) and c.func.id == name for c in calls))


if __name__ == "__main__":
    unittest.main()
