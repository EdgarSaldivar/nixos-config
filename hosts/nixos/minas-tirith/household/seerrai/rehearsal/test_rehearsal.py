"""Synthetic-only checks: no Docker, subprocesses, network, or real config reads."""

from contextlib import redirect_stderr, redirect_stdout
import io
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import warnings

if __package__:
    from . import render
else:
    import render


class RehearsalTests(unittest.TestCase):
    def setUp(self):
        self.fixture = Path(tempfile.mkdtemp(prefix="test fixture-", dir=render.FIXTURES))
        self.addCleanup(self.cleanup_fixture, self.fixture)
        for name, content in render.EXPECTED_FILES.items():
            (self.fixture / name).write_bytes(content)

    def cleanup_fixture(self, directory):
        for child in directory.iterdir():
            if child.is_dir() and not child.is_symlink():
                self.cleanup_fixture(child)
            else:
                child.unlink()
        try:
            directory.rmdir()
        except PermissionError:
            # Some managed macOS sandboxes permit creating/unlinking files but
            # deny rmdir. Avoid TemporaryDirectory's recursive retry on 3.9.
            warnings.warn("Sandbox denied removing test fixture directories; files were removed",
                          RuntimeWarning)

    def test_shipped_fixture_and_deterministic_read_only_render(self):
        before = {path.name: path.read_bytes() for path in self.fixture.iterdir()}
        argv = render.render(self.fixture)
        self.assertEqual(argv, render.render(self.fixture))
        self.assertEqual(before, {p.name: p.read_bytes() for p in self.fixture.iterdir()})
        self.assertEqual(render.validate_fixture(render.FIXTURES / "synthetic"),
                         render.FIXTURES / "synthetic")
        self.assertEqual(argv[-3], render.pinned_image())
        self.assertIn("@sha256:", argv[-3])

    def test_isolation_and_resource_contract(self):
        argv = render.render(self.fixture)
        self.assertEqual(argv[:2], ["docker", "run"])
        expected = {
            "--rm", "--restart=no", "--pull=never", "--network=none",
            "--user=1000:1000", "--read-only", "--cap-drop=ALL",
            "--security-opt=no-new-privileges=true", "--ipc=private",
            "--shm-size=16m", "--pids-limit=128", "--cpus=1",
            "--memory=1g", "--memory-swap=1g", "--ulimit=nofile=1024:1024",
            "--ulimit=core=0:0", "--stop-timeout=10", "--no-healthcheck",
            "--log-driver=none", "--workdir=/app", "--entrypoint=/bin/sh",
            "--tmpfs=/app/config:rw,noexec,nosuid,nodev,size=64m,uid=1000,gid=1000,mode=0700",
            "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=64m,uid=1000,gid=1000,mode=0700",
            "--mount",
            f"type=bind,source={self.fixture},target=/rehearsal-fixture,readonly",
        }
        # Exact allowlist catches added port/env/privilege/socket/device options,
        # additional mounts and duplicate flags that override isolation settings.
        self.assertEqual(set(argv[2:-3]), expected)
        self.assertEqual(len(argv[2:-3]), len(expected))
        self.assertEqual(argv[-2:], ["-c", "cp /rehearsal-fixture/settings.json "
                                    "/app/config/settings.json && exec node dist/index.js"])

    def test_real_and_outside_paths_rejected_before_inspection(self):
        paths = ("/usr/local/etc/docker-overseer", "/usr/local/etc/seerrai",
                 "/usr/local/etc/seerrai/synthetic", "/etc", "/", "/tmp/synthetic",
                 render.HERE, render.FIXTURES,
                 self.fixture / ".." / self.fixture.name)
        with patch.object(Path, "lstat", side_effect=AssertionError("must not inspect")):
            for path in paths:
                with self.subTest(path=path), self.assertRaises(ValueError):
                    render.render(path)

    def test_extra_file_and_directory_rejected(self):
        path = self.fixture / "copied.db"
        path.write_bytes(b"synthetic extra")
        with self.assertRaises(ValueError):
            render.render(self.fixture)
        path.unlink()
        (self.fixture / "db").mkdir()
        with self.assertRaises(ValueError):
            render.render(self.fixture)

    def test_missing_marker_rejected(self):
        (self.fixture / "SYNTHETIC_ONLY").unlink()
        with self.assertRaises(ValueError):
            render.render(self.fixture)

    def test_changed_settings_and_marker_rejected_without_echoing_contents(self):
        for name in render.EXPECTED_FILES:
            with self.subTest(name=name):
                path = self.fixture / name
                path.write_bytes(b"synthetic-invalid-content")
                out, err = io.StringIO(), io.StringIO()
                with redirect_stdout(out), redirect_stderr(err):
                    self.assertEqual(render.main(["--fixture-dir", str(self.fixture)]), 1)
                self.assertEqual(out.getvalue(), "")
                self.assertNotIn("synthetic-invalid-content", err.getvalue())
                path.write_bytes(render.EXPECTED_FILES[name])

    def test_same_size_modified_seed_rejected(self):
        path = self.fixture / "settings.json"
        path.write_bytes(path.read_bytes().replace(b"plex", b"xxxx"))
        with self.assertRaises(ValueError):
            render.render(self.fixture)

    def test_file_links_rejected(self):
        path = self.fixture / "settings.json"
        path.unlink()
        seed = render.FIXTURES / "synthetic" / "settings.json"
        path.symlink_to(seed)
        with self.assertRaises(ValueError):
            render.render(self.fixture)
        path.unlink()
        os.link(seed, path)
        try:
            with self.assertRaises(ValueError):
                render.render(self.fixture)
        finally:
            path.unlink()

    def test_directory_and_ancestor_symlinks_rejected(self):
        link = self.fixture / "linked"
        link.symlink_to(render.FIXTURES / "synthetic", target_is_directory=True)
        with patch.object(render, "FIXTURES", self.fixture):
            with self.assertRaises(ValueError):
                render.render(link)
        link.unlink()
        link.symlink_to(render.FIXTURES, target_is_directory=True)
        with patch.object(render, "FIXTURES", link):
            with self.assertRaises(ValueError):
                render.render(link / "synthetic")

    def test_fifo_rejected_without_opening(self):
        path = self.fixture / "settings.json"
        path.unlink()
        os.mkfifo(path)
        with self.assertRaises(ValueError):
            render.render(self.fixture)

    def test_mount_separator_rejected_and_spaces_preserved(self):
        for suffix in (",readonly=false", "\n", "\r", "\x00"):
            with self.subTest(suffix=suffix), self.assertRaises(ValueError):
                render.render(render.FIXTURES / ("synthetic" + suffix))
        self.assertIn(" ", str(self.fixture))
        argv = render.render(self.fixture)
        self.assertIn(f"type=bind,source={self.fixture},target=/rehearsal-fixture,readonly", argv)

    def test_pin_is_read_from_sibling_and_must_be_literal_digest(self):
        with patch.object(Path, "read_text", return_value='NEW_IMAGE = "latest"'):
            with self.assertRaises(ValueError):
                render.pinned_image()
        for source in ("", 'NEW_IMAGE = fetch_image()',
                       'NEW_IMAGE = "x"\nNEW_IMAGE = "y"', "NEW_IMAGE = 42"):
            with self.subTest(source=source), patch.object(Path, "read_text", return_value=source):
                with self.assertRaises(ValueError):
                    render.pinned_image()
        image = "ghcr.io/corruptmods/seerr-ai:test@sha256:" + "a" * 64
        with patch.object(Path, "read_text", return_value=f"NEW_IMAGE = {image!r}"):
            self.assertEqual(render.pinned_image(), image)

    def test_cli_outputs_only_json_argv(self):
        out = io.StringIO()
        with redirect_stdout(out):
            self.assertEqual(render.main(["--fixture-dir", str(self.fixture)]), 0)
        self.assertEqual(json.loads(out.getvalue()), render.render(self.fixture))

    def test_no_execution_or_extra_options(self):
        for args in ([], ["--fixture-dir", str(self.fixture), "--execute"],
                     ["--fixture-dir", str(self.fixture), "--image", "latest"]):
            with self.subTest(args=args), redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    render.main(args)


if __name__ == "__main__":
    unittest.main()
