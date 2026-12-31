"""Offline synthetic tests. Linux additionally exercises actual O_TMPFILE/linkat."""

from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import stat
import sys
import tempfile
import unittest
from unittest.mock import patch

import handoff
import render


CONTENT = b"Synthetic book fixture\n" * 10000
DIGEST = hashlib.sha256(CONTENT).hexdigest()


def remove_fixture(root):
    # Never follow the deliberately hostile symlinks created by these tests.
    for child in root.iterdir():
        if child.is_symlink() or not child.is_dir():
            child.unlink()
        else:
            remove_fixture(child)
    root.rmdir()


class TransferTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="bookorbit-test-"))
        if os.environ.get("BOOKORBIT_TEST_KEEP_FIXTURES") != "1":
            self.addCleanup(remove_fixture, self.root)
        self.source = self.root / "source"
        self.dock = self.root / "dock"
        self.source.mkdir()
        self.dock.mkdir()
        self.book = self.source / "book.epub"
        self.book.write_bytes(CONTENT)
        if sys.platform != "linux":
            # Portable test adapter only: stage OUTSIDE the synthetic dock and
            # use a real no-clobber hard link. Production has no such fallback.
            @contextmanager
            def staging(_dock_fd):
                with tempfile.NamedTemporaryFile(dir=self.root) as output:
                    self.staged_path = output.name
                    yield output.fileno()

            def publish(_fd, dock_fd, name):
                os.link(self.staged_path, name, dst_dir_fd=dock_fd)

            self.enter_patch(patch.object(handoff, "anonymous_file", staging))
            self.enter_patch(patch.object(handoff, "publish_file", publish))

    def enter_patch(self, patcher):
        result = patcher.start()
        self.addCleanup(patcher.stop)
        return result

    def transfer(self, **overrides):
        args = dict(source_root=self.source, dock_root=self.dock, filename="book.epub",
                    size=len(CONTENT), sha256=DIGEST, completed=True)
        args.update(overrides)
        handoff.transfer(**args)

    def assert_empty(self):
        self.assertEqual(list(self.dock.iterdir()), [])

    def test_success_preserves_seeding_source_and_publishes_copy(self):
        before = handoff.snapshot(self.book.stat())
        self.transfer()
        result = self.dock / "book.epub"
        self.assertEqual(result.read_bytes(), CONTENT)
        self.assertEqual(self.book.read_bytes(), CONTENT)
        self.assertEqual(handoff.snapshot(self.book.stat()), before)
        self.assertNotEqual(result.stat().st_ino, self.book.stat().st_ino)
        self.assertEqual(stat.S_IMODE(result.stat().st_mode), 0o640)
        self.assertEqual(result.stat().st_nlink, 1)
        self.assertEqual(list(self.dock.iterdir()), [result])

    def test_only_explicit_file_is_copied(self):
        (self.source / "other.epub").write_bytes(b"not selected")
        self.transfer()
        self.assertEqual([p.name for p in self.dock.iterdir()], ["book.epub"])

    def test_traversal_hidden_paths_and_partial_names_rejected(self):
        for name in ("", ".", "..", "../book.epub", "/book.epub", "dir/book.epub",
                     "dir\\book.epub", ".book.epub", "book.epub.!qB", "book.part",
                     "book.partial", "book.tmp", "book\nepub", "book\x00epub"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.transfer(filename=name)
        self.assert_empty()

    def test_completion_ack_required(self):
        with self.assertRaises(ValueError):
            self.transfer(completed=False)
        self.assert_empty()

    def test_missing_source(self):
        with self.assertRaises(FileNotFoundError):
            self.transfer(filename="missing.epub")
        self.assert_empty()

    def test_symlink_source_rejected(self):
        (self.source / "link.epub").symlink_to(self.book)
        with self.assertRaises(OSError):
            self.transfer(filename="link.epub")
        self.assert_empty()

    def test_hardlink_source_rejected(self):
        os.link(self.book, self.root / "outside.epub")
        with self.assertRaises(ValueError):
            self.transfer()
        self.assert_empty()

    def test_fifo_and_directory_rejected(self):
        os.mkfifo(self.source / "pipe.epub")
        (self.source / "dir.epub").mkdir()
        for name in ("pipe.epub", "dir.epub"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                self.transfer(filename=name)
        self.assert_empty()

    def test_symlink_mount_roots_rejected(self):
        for key, target in (("source_root", self.source), ("dock_root", self.dock)):
            alias = self.root / key
            alias.symlink_to(target)
            with self.subTest(key=key), self.assertRaises(OSError):
                self.transfer(**{key: alias})
        self.assert_empty()

    def test_same_source_and_destination_rejected(self):
        with self.assertRaises(ValueError):
            self.transfer(dock_root=self.source)

    def test_bad_size_and_digest(self):
        for options in ({"size": 0}, {"size": len(CONTENT) - 1},
                        {"size": len(CONTENT) + 1}, {"sha256": "0" * 64},
                        {"sha256": "bad"}):
            with self.subTest(options=options), self.assertRaises(ValueError):
                self.transfer(**options)
            self.assert_empty()

    def test_no_overwrite_or_repeat(self):
        self.transfer()
        before = (self.dock / "book.epub").stat()
        with self.assertRaises(FileExistsError):
            self.transfer()
        self.assertEqual((self.dock / "book.epub").stat().st_ino, before.st_ino)

    def test_existing_directory_rejected(self):
        target = self.dock / "book.epub"
        target.mkdir()
        with self.assertRaises(FileExistsError):
            self.transfer()
        self.assertTrue(target.is_dir())

    def test_dangling_destination_link_rejected(self):
        target = self.dock / "book.epub"
        target.symlink_to(self.root / "nonexistent")
        with self.assertRaises(FileExistsError):
            self.transfer()
        self.assertTrue(target.is_symlink())
        self.assertFalse((self.root / "nonexistent").exists())

    def test_destination_race_is_no_clobber(self):
        original = handoff.publish_file

        def raced(*args):
            (self.dock / "book.epub").write_bytes(b"racing writer")
            original(*args)

        with patch.object(handoff, "publish_file", raced), self.assertRaises(FileExistsError):
            self.transfer()
        self.assertEqual((self.dock / "book.epub").read_bytes(), b"racing writer")

    def test_source_replaced_or_modified_before_publication(self):
        original = handoff.copy_verified
        for replace in (False, True):
            self.book.write_bytes(CONTENT)

            def changed(*args):
                original(*args)
                if replace:
                    self.book.unlink()
                self.book.write_bytes(b"changed")

            with patch.object(handoff, "copy_verified", changed), self.assertRaises(ValueError):
                self.transfer()
            self.assert_empty()

    def test_interruption_and_disk_full_leave_no_dock_entry(self):
        real_write = os.write
        for failure in (OSError("synthetic ENOSPC"), KeyboardInterrupt()):
            def interrupted(fd, data):
                real_write(fd, data[:7])
                self.assert_empty()
                raise failure

            with patch.object(handoff.os, "write", interrupted), self.assertRaises(type(failure)):
                self.transfer()
            self.assert_empty()

    def test_short_writes_are_completed_without_partial_visibility(self):
        real_write = os.write

        def short_write(fd, data):
            self.assert_empty()
            return real_write(fd, data[:4096])

        with patch.object(handoff.os, "write", short_write):
            self.transfer()
        self.assertEqual((self.dock / "book.epub").read_bytes(), CONTENT)

    def test_failed_sync_prevents_publication(self):
        with patch.object(handoff.os, "fsync", side_effect=OSError("sync failed")):
            with self.assertRaises(OSError):
                self.transfer()
        self.assert_empty()

    def test_destination_corruption_is_detected_before_publication(self):
        original = os.write

        def corrupt(fd, data):
            return original(fd, b"!" * len(data))

        with patch.object(handoff.os, "write", corrupt), self.assertRaises(ValueError):
            self.transfer()
        self.assert_empty()

    def test_unsupported_publication_fails_without_named_fallback(self):
        with patch.object(handoff, "publish_file", side_effect=OSError("not supported")):
            with self.assertRaises(OSError):
                self.transfer()
        self.assert_empty()

    def test_directory_sync_failure_leaves_only_complete_file(self):
        original = os.fsync

        def sync(fd):
            if stat.S_ISDIR(os.fstat(fd).st_mode):
                raise OSError("directory sync failed")
            original(fd)

        with patch.object(handoff.os, "fsync", sync), self.assertRaises(OSError):
            self.transfer()
        self.assertEqual((self.dock / "book.epub").read_bytes(), CONTENT)

    @unittest.skipUnless(sys.platform == "linux", "actual O_TMPFILE/linkat requires Linux")
    def test_linux_unnamed_inode_has_no_directory_entry(self):
        fd = os.open(self.dock, os.O_RDONLY | os.O_DIRECTORY)
        try:
            with handoff.anonymous_file(fd) as output:
                os.write(output, b"incomplete")
                self.assertEqual(os.fstat(output).st_nlink, 0)
                self.assert_empty()
            self.assert_empty()
        finally:
            os.close(fd)


class ManifestTests(unittest.TestCase):
    def manifest(self, **overrides):
        args = dict(name="bookorbit-handoff-synthetic", image="python@sha256:" + "a" * 64,
                    filename="book.epub", size=len(CONTENT), sha256=DIGEST, completed=True)
        args.update(overrides)
        return json.loads(json.dumps(render.candidate(**args)))

    def test_candidate_is_suspended_bounded_and_isolated(self):
        config, policy, job = self.manifest()["items"]
        self.assertEqual([config["kind"], policy["kind"], job["kind"]],
                         ["ConfigMap", "NetworkPolicy", "Job"])
        for item in (config, policy, job):
            self.assertEqual(item["metadata"]["namespace"], "bookorbit")
        self.assertTrue(config["immutable"])
        self.assertEqual(config["data"]["handoff.py"], Path(handoff.__file__).read_text())
        spec = job["spec"]
        self.assertTrue(spec["suspend"])
        self.assertEqual([spec[k] for k in ("backoffLimit", "parallelism", "completions")], [0, 1, 1])
        self.assertEqual(spec["activeDeadlineSeconds"], 1800)
        pod = spec["template"]["spec"]
        self.assertEqual(pod["nodeSelector"], {"kubernetes.io/hostname": "minas-tirith"})
        self.assertFalse(pod["automountServiceAccountToken"])
        self.assertFalse(pod["enableServiceLinks"])
        self.assertEqual(pod["restartPolicy"], "Never")
        self.assertEqual(pod["securityContext"], {
            "runAsNonRoot": True, "runAsUser": 1000, "runAsGroup": 1000,
            "seccompProfile": {"type": "RuntimeDefault"},
        })
        self.assertEqual(len(pod["containers"]), 1)
        container = pod["containers"][0]
        self.assertEqual(container["imagePullPolicy"], "Never")
        self.assertEqual(container["securityContext"], {
            "allowPrivilegeEscalation": False, "readOnlyRootFilesystem": True,
            "capabilities": {"drop": ["ALL"]},
        })
        self.assertEqual(container["command"], ["python3", "-I", "-B", "/code/handoff.py"])
        self.assertEqual(container["args"], ["--file=book.epub", "--size", str(len(CONTENT)),
                                             "--sha256", DIGEST, "--completed"])
        self.assertEqual(container["volumeMounts"], [
            {"name": "source", "mountPath": "/source", "readOnly": True},
            {"name": "dock", "mountPath": "/dock", "readOnly": False},
            {"name": "code", "mountPath": "/code", "readOnly": True},
        ])
        self.assertEqual(pod["volumes"], [
            {"name": "source", "persistentVolumeClaim": {
                "claimName": "bookorbit-complete", "readOnly": True}},
            {"name": "dock", "persistentVolumeClaim": {
                "claimName": "bookorbit-dock", "readOnly": False}},
            {"name": "code", "configMap": {"name": config["metadata"]["name"], "defaultMode": 292}},
        ])
        self.assertEqual(policy["spec"], {
            "podSelector": {"matchLabels": spec["template"]["metadata"]["labels"]},
            "policyTypes": ["Ingress", "Egress"], "ingress": [], "egress": [],
        })
        self.assertEqual(spec["template"]["metadata"]["labels"], {"app": "bookorbit-handoff"})
        for prohibited in ("env", "envFrom", "ports"):
            self.assertNotIn(prohibited, container)
        for prohibited in ("initContainers", "hostNetwork", "hostPID", "hostIPC", "imagePullSecrets"):
            self.assertNotIn(prohibited, pod)

    def test_invalid_or_unacknowledged_requests_fail(self):
        for options in ({"name": "bad/name"}, {"image": "python:latest"},
                        {"completed": False}, {"filename": "../outside"}):
            with self.subTest(options=options), self.assertRaises(ValueError):
                self.manifest(**options)

    def test_option_like_filename_remains_one_literal_argument(self):
        manifest = self.manifest(filename="--synthetic.epub")
        args = manifest["items"][-1]["spec"]["template"]["spec"]["containers"][0]["args"]
        self.assertEqual(args[0], "--file=--synthetic.epub")

    def test_source_binding(self):
        pv, claim = json.loads(Path(__file__).with_name("source-candidate.json").read_text())["items"]
        self.assertEqual(pv["spec"]["local"], {"path": "/storage/Media/Torrents/bookorbit-complete"})
        self.assertEqual(pv["spec"]["claimRef"], claim["metadata"])
        self.assertEqual(claim["metadata"], {"namespace": "bookorbit", "name": "bookorbit-complete"})
        self.assertEqual(claim["spec"]["volumeName"], pv["metadata"]["name"])
        self.assertEqual(pv["spec"]["persistentVolumeReclaimPolicy"], "Retain")
        terms = pv["spec"]["nodeAffinity"]["required"]["nodeSelectorTerms"]
        self.assertEqual(terms, [{"matchExpressions": [{"key": "kubernetes.io/hostname",
                                                       "operator": "In", "values": ["minas-tirith"]}]}])
        for item in (pv, claim):
            self.assertEqual(item["spec"]["storageClassName"], "")
            self.assertEqual(item["spec"]["accessModes"], ["ReadOnlyMany"])

    def test_existing_claim_identity_matches_repository(self):
        existing = json.loads(Path(__file__).resolve().parent.parent.joinpath("bookorbit.json").read_text())
        claims = [item for item in existing["items"] if item["kind"] == "PersistentVolumeClaim"
                  and item["metadata"]["name"] == "bookorbit-dock"]
        self.assertEqual(len(claims), 1)
        self.assertEqual(claims[0]["spec"]["accessModes"], ["ReadWriteOnce"])


if __name__ == "__main__":
    if os.environ.get("BOOKORBIT_TEST_KEEP_FIXTURES") == "1":
        print("Fixture cleanup disabled explicitly; fixtures retained under " + tempfile.gettempdir(), flush=True)
    if sys.platform != "linux":
        print("Portable staging adapter enabled; real O_TMPFILE/linkat requires Linux.", flush=True)
    unittest.main(verbosity=2)
