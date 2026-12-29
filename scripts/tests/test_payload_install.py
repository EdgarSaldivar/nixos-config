"""Offline checks for the pinned Deluge payload installer and generated guards."""

import asyncio
import base64
import hashlib
import importlib.util
import os
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock


INSTALLER_PATH = Path(__file__).resolve().parents[1] / "deluge_payload" / "install.py"
SPEC = importlib.util.spec_from_file_location("payload_install", INSTALLER_PATH)
installer = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(installer)

MANAGER_SOURCE = """from deluge.error import AddTorrentError

class TorrentManager:
    async def prefetch_metadata(self, magnet, timeout):
        raise AssertionError("existing UI prefetch must remain separate")

    def __init__(self):
        self.calls = []

    def _build_torrent_options(self, options):
        return options or {}

    def add(self, torrent_info=None, magnet=None, options=None, state=None):
        options = self._build_torrent_options(options)
        self.calls.append((torrent_info, magnet, options, state))
        return "added"

    async def add_async(self, torrent_info=None, magnet=None, options=None, state=None):
        options = self._build_torrent_options(options)
        self.calls.append((torrent_info, magnet, options, state))
        return "added async"
"""
CORE_SOURCE = """from base64 import b64decode

class Core:
    @export
    def add_torrent_magnet(self, uri: str, options: dict) -> str:
        return self.torrentmanager.add(magnet=uri, options=options)
"""
POLICY_SOURCE = (
    b"def validate_payload(info, options):\n"
    b"    if options.get('deny'):\n"
    b"        raise ValueError('private policy detail')\n"
)


class AddTorrentError(Exception):
    pass


class FakeInfo:
    def __init__(self, encoded):
        self.encoded = encoded
        self.trackers = []

    def info_hash(self):
        return "expected-id"

    def add_tracker(self, tracker, tier):
        self.trackers.append((tracker, tier))

    def info_section(self):
        return b"de"


class FakeManager:
    def __init__(self, metadata):
        self.metadata = metadata
        self.prefetch_calls = []
        self.add_calls = []

    async def prefetch_payload_metadata(self, uri, seconds):
        self.prefetch_calls.append((uri, seconds))
        if isinstance(self.metadata, Exception):
            raise self.metadata
        return self.metadata

    def add(self, **kwargs):
        self.add_calls.append(kwargs)
        return "added"


def module_stubs(trackers=("udp://first", "udp://second"), tiers=(0, 2)):
    deluge = types.ModuleType("deluge")
    deluge.__path__ = []
    core_package = types.ModuleType("deluge.core")
    core_package.__path__ = []
    errors = types.ModuleType("deluge.error")
    errors.AddTorrentError = AddTorrentError
    decorators = types.ModuleType("deluge.decorators")
    decorators.maybe_coroutine = lambda function: function
    policy = types.ModuleType("deluge.core.payload_policy")
    exec(POLICY_SOURCE, policy.__dict__)
    libtorrent = types.ModuleType("libtorrent")
    libtorrent.torrent_info = FakeInfo
    libtorrent.torrent_flags = types.SimpleNamespace(upload_mode=1, duplicate_is_error=2, apply_ip_filter=4, update_subscribe=8)
    libtorrent.parse_magnet_uri = lambda uri: types.SimpleNamespace(
        trackers=trackers, tracker_tiers=tiers, flags=48
    )
    twisted = types.ModuleType("twisted")
    twisted.__path__ = []
    internet = types.ModuleType("twisted.internet")
    internet.__path__ = []
    internet.reactor = object()
    task = types.ModuleType("twisted.internet.task")

    async def defer_later(reactor, delay, callback):
        callback()

    task.deferLater = defer_later
    internet.task = task
    modules = {
        "deluge": deluge,
        "deluge.core": core_package,
        "deluge.error": errors,
        "deluge.decorators": decorators,
        "deluge.core.payload_policy": policy,
        "libtorrent": libtorrent,
        "twisted": twisted,
        "twisted.internet": internet,
        "twisted.internet.task": task,
    }
    return modules, libtorrent


class InstallerTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.core_dir = self.root / "deluge" / "core"
        self.core_dir.mkdir(parents=True)
        self.policy_path = self.root / "policy.py"
        self.policy_path.write_bytes(POLICY_SOURCE)
        self.script_path = self.root / "install.py"
        self.script_path.write_text("# synthetic installer location\n")
        self.manager_path = self.core_dir / "torrentmanager.py"
        self.core_path = self.core_dir / "core.py"
        self.manager_path.write_text(MANAGER_SOURCE)
        self.core_path.write_text(CORE_SOURCE)
        self.hashes = {
            "torrentmanager.py": hashlib.sha256(self.manager_path.read_bytes()).hexdigest(),
            "core.py": hashlib.sha256(self.core_path.read_bytes()).hexdigest(),
        }
        self.addCleanup(mock.patch.stopall)
        mock.patch.object(installer, "__file__", str(self.script_path)).start()
        mock.patch.dict(installer.EXPECTED_HASHES, self.hashes, clear=True).start()

    def install(self):
        installer.install(self.core_dir)

    def test_installs_policy_and_both_patches(self):
        self.install()
        manager = self.manager_path.read_text()
        core = self.core_path.read_text()
        self.assertEqual(manager.count("validate_payload(torrent_info, options)"), 2)
        self.assertEqual(manager.count("async def prefetch_payload_metadata"), 1)
        self.assertIn("@maybe_coroutine\n    async def add_torrent_magnet", core)
        self.assertIn("from deluge.decorators import maybe_coroutine", core)
        self.assertEqual((self.core_dir / "payload_policy.py").read_bytes(), POLICY_SOURCE)
        compile(manager, str(self.manager_path), "exec")
        compile(core, str(self.core_path), "exec")

    def test_hash_mismatch_changes_nothing(self):
        self.core_path.write_text(CORE_SOURCE + "# drift\n")
        with self.assertRaisesRegex(installer.InstallationError, "SHA256"):
            self.install()
        self.assertEqual(self.manager_path.read_text(), MANAGER_SOURCE)
        self.assertFalse((self.core_dir / "payload_policy.py").exists())

    def test_missing_marker_changes_nothing(self):
        changed = MANAGER_SOURCE.replace(installer.OPTIONS_LINE, "        options = {}\n", 1)
        self.manager_path.write_text(changed)
        installer.EXPECTED_HASHES["torrentmanager.py"] = hashlib.sha256(
            self.manager_path.read_bytes()
        ).hexdigest()
        with self.assertRaisesRegex(installer.InstallationError, "expected 2 occurrence"):
            self.install()
        self.assertEqual(self.core_path.read_text(), CORE_SOURCE)
        self.assertFalse((self.core_dir / "payload_policy.py").exists())

    def test_compile_failure_changes_nothing(self):
        changed = CORE_SOURCE + "def broken(:\n"
        self.core_path.write_text(changed)
        installer.EXPECTED_HASHES["core.py"] = hashlib.sha256(
            self.core_path.read_bytes()
        ).hexdigest()
        with self.assertRaises(SyntaxError):
            self.install()
        self.assertEqual(self.manager_path.read_text(), MANAGER_SOURCE)
        self.assertEqual(self.core_path.read_text(), changed)
        self.assertFalse((self.core_dir / "payload_policy.py").exists())

    def test_manager_guards_both_add_paths_and_skips_restore(self):
        self.install()
        modules, _ = module_stubs()
        namespace = {}
        with mock.patch.dict(sys.modules, modules):
            exec(self.manager_path.read_text(), namespace)
            manager = namespace["TorrentManager"]()
            info = object()
            self.assertEqual(manager.add(torrent_info=info), "added")
            self.assertEqual(asyncio.run(manager.add_async(torrent_info=info)), "added async")
            for method in (manager.add, manager.add_async):
                with self.assertRaisesRegex(AddTorrentError, "metadata is required"):
                    result = method()
                    if asyncio.iscoroutine(result):
                        asyncio.run(result)
                with self.assertRaisesRegex(AddTorrentError, "payload is not allowed") as caught:
                    result = method(torrent_info=info, options={"deny": True})
                    if asyncio.iscoroutine(result):
                        asyncio.run(result)
                self.assertNotIn("private policy detail", str(caught.exception))
                result = method(state=object(), options={"deny": True})
                if asyncio.iscoroutine(result):
                    asyncio.run(result)
            self.assertEqual(len(manager.calls), 4)

    def test_prefetch_uses_upload_mode_and_removes_temporary_torrent(self):
        self.install()
        modules, libtorrent = module_stubs()
        namespace = {}

        class Handle:
            def __init__(self, metadata_available):
                self.metadata_available = metadata_available

            def has_metadata(self):
                return self.metadata_available

            def torrent_file(self):
                return FakeInfo(b"")

            def info_hash(self):
                return "expected-id"

        class Session:
            def __init__(self, handle):
                self.handle = handle
                self.added = []
                self.removed = []

            def add_torrent(self, params):
                self.added.append(params)
                assert os.path.isdir(params.save_path)
                return self.handle

            def remove_torrent(self, handle):
                self.removed.append(handle)

        with mock.patch.dict(sys.modules, modules):
            exec(self.manager_path.read_text(), namespace)
            manager = namespace["TorrentManager"]()
            for available, expected_info in (
                (True, base64.b64encode(b"de").decode()),
                (False, ""),
            ):
                session = Session(Handle(available))
                manager.session = session
                result = asyncio.run(manager.prefetch_payload_metadata("magnet:?xt=urn:btih:x", 0))
                self.assertEqual(result, ("expected-id", expected_info))
                self.assertEqual(session.removed, [session.handle])
                self.assertEqual(session.added[0].flags, 15)
                self.assertFalse(os.path.exists(session.added[0].save_path))

    def make_core(self, metadata, trackers=("udp://first", "udp://second"), tiers=(0, 2)):
        if self.core_path.read_text() == CORE_SOURCE:
            self.install()
        modules, libtorrent = module_stubs(trackers, tiers)
        namespace = {"export": lambda function: function, "lt": libtorrent}
        with mock.patch.dict(sys.modules, modules):
            exec(self.core_path.read_text(), namespace)
        core = namespace["Core"]()
        core.torrentmanager = FakeManager(metadata)
        return core, modules

    def test_magnet_prefetches_validates_and_preserves_tracker_tiers(self):
        raw = b"d3:foo3:bare"
        core, modules = self.make_core(("expected-id", base64.b64encode(raw).decode()))
        with mock.patch.dict(sys.modules, modules):
            result = asyncio.run(core.add_torrent_magnet("magnet:?xt=urn:btih:x", {}))
            self.assertEqual(result, "added")
        manager = core.torrentmanager
        self.assertEqual(manager.prefetch_calls, [("magnet:?xt=urn:btih:x", 25)])
        self.assertEqual(len(manager.add_calls), 1)
        call = manager.add_calls[0]
        self.assertEqual(call["magnet"], "magnet:?xt=urn:btih:x")
        self.assertEqual(call["torrent_info"].encoded, b"d4:info" + raw + b"e")
        self.assertEqual(call["torrent_info"].trackers, [("udp://first", 0), ("udp://second", 2)])

    def test_manager_error_is_not_reclassified_as_metadata_failure(self):
        core, modules = self.make_core(("expected-id", base64.b64encode(b"de").decode()))
        with mock.patch.dict(sys.modules, modules):
            with mock.patch.object(core.torrentmanager, "add", side_effect=AddTorrentError("duplicate")):
                with self.assertRaisesRegex(AddTorrentError, "^duplicate$"):
                    asyncio.run(core.add_torrent_magnet("magnet:?xt=urn:btih:x", {}))

    def test_prefetch_reports_operational_errors_without_private_details(self):
        for error, expected in (
            (AddTorrentError("duplicate private"), "Duplicate torrent"),
            (AddTorrentError("private"), "Magnet metadata prefetch failed"),
            (RuntimeError("torrent already exists private"), "Duplicate torrent"),
            (RuntimeError("duplicate torrent private"), "Duplicate torrent"),
            (OSError(28, "private"), "Magnet metadata storage failure"),
            (RuntimeError("private"), "Magnet metadata prefetch failed"),
        ):
            core, modules = self.make_core(error)
            with mock.patch.dict(sys.modules, modules):
                with self.assertRaisesRegex(AddTorrentError, "^" + expected + "$"):
                    asyncio.run(core.add_torrent_magnet("magnet:?xt=urn:btih:x", {}))
            self.assertEqual(core.torrentmanager.add_calls, [])

    def test_magnet_rejects_uninspected_metadata_and_mapping(self):
        cases = [
            ("no metadata", ("expected-id", "")),
            ("invalid base64", ("expected-id", "!!")),
            ("empty decoded metadata", ("expected-id", base64.b64encode(b"").decode())),
            ("hash mismatch", ("wrong-id", base64.b64encode(b"de").decode())),
            ("prefetch failure", TimeoutError("private timeout detail")),
        ]
        for name, metadata in cases:
            with self.subTest(name=name):
                core, modules = self.make_core(metadata)
                with mock.patch.dict(sys.modules, modules):
                    with self.assertRaisesRegex(
                        AddTorrentError, "could not be validated"
                    ) as caught:
                        asyncio.run(core.add_torrent_magnet("magnet:?xt=urn:btih:x", {}))
                self.assertEqual(core.torrentmanager.add_calls, [])
                self.assertNotIn("private", str(caught.exception))

        core, modules = self.make_core(("expected-id", base64.b64encode(b"de").decode()))
        with mock.patch.dict(sys.modules, modules):
            with self.assertRaisesRegex(AddTorrentError, "File mapping"):
                asyncio.run(core.add_torrent_magnet("magnet:?xt=urn:btih:x", {"mapped_files": {0: "renamed.mkv"}}))
        self.assertEqual(core.torrentmanager.prefetch_calls, [])
        self.assertEqual(core.torrentmanager.add_calls, [])

    def test_magnet_rejects_missing_tracker_tier(self):
        core, modules = self.make_core(
            ("expected-id", base64.b64encode(b"de").decode()), tiers=(0,)
        )
        with mock.patch.dict(sys.modules, modules):
            with self.assertRaises(AddTorrentError):
                asyncio.run(core.add_torrent_magnet("magnet:?xt=urn:btih:x", {}))
        self.assertEqual(core.torrentmanager.add_calls, [])


if __name__ == "__main__":
    unittest.main()
