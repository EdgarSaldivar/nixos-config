#!/usr/bin/env python3
"""Install the payload policy into the pinned Deluge core sources."""

import ast
import hashlib
import os
import stat
import sys
import tempfile
from pathlib import Path


EXPECTED_HASHES = {
    "torrentmanager.py": "b06a849e2ea500c63f7a767b264bbdf832eac8fce4bb2bd4f70128c4346dbfce",
    "core.py": "08d181df6e98f70ed87c65da7a84b9b5875710bc9e95ea39409e27cacadfd553",
}

OPTIONS_LINE = "        options = self._build_torrent_options(options)\n"
MANAGER_GUARD = """        if state is None:
            from deluge.core.payload_policy import validate_payload

            if torrent_info is None:
                raise AddTorrentError("Torrent metadata is required for payload validation")
            try:
                validate_payload(torrent_info, options)
            except ValueError:
                raise AddTorrentError("Torrent payload is not allowed") from None
"""
MANAGER_PREFETCH = """    async def prefetch_payload_metadata(self, uri, timeout):
        # A separate, temporary torrent in upload mode can fetch metadata only.
        import tempfile
        import time
        from base64 import b64encode

        import libtorrent as lt
        from twisted.internet import reactor, task

        params = lt.parse_magnet_uri(uri)
        # Mirror Deluge's metadata-only flags. Auto-management can otherwise
        # clear upload mode, and a paused handle cannot acquire metadata.
        params.flags = (lt.torrent_flags.upload_mode | lt.torrent_flags.duplicate_is_error
                        | lt.torrent_flags.apply_ip_filter | lt.torrent_flags.update_subscribe)
        deadline = time.monotonic() + timeout
        with tempfile.TemporaryDirectory(prefix="deluge-metadata-") as save_path:
            params.save_path = save_path
            handle = self.session.add_torrent(params)
            try:
                while True:
                    if handle.has_metadata():
                        info = handle.torrent_file()
                        raw_info = info.info_section()
                        if raw_info:
                            return str(handle.info_hash()), b64encode(raw_info).decode("ascii")
                    if time.monotonic() >= deadline:
                        return str(handle.info_hash()), ""
                    await task.deferLater(reactor, 0.25, lambda: None)
            finally:
                self.session.remove_torrent(handle)

"""

MAGNET_HEADER = (
    "    @export\n"
    "    def add_torrent_magnet(self, uri: str, options: dict) -> str:\n"
)
MAGNET_RETURN = "        return self.torrentmanager.add(magnet=uri, options=options)\n"
MAGNET_BODY = """        from deluge.error import AddTorrentError

        if options is None:
            options = {}
        if not isinstance(options, dict):
            raise AddTorrentError("Invalid torrent options")
        if options.get("mapped_files"):
            raise AddTorrentError("File mapping is not supported for magnets")

        try:
            torrent_id, encoded_info = await self.torrentmanager.prefetch_payload_metadata(uri, 25)
        except TimeoutError:
            raise AddTorrentError("Magnet metadata could not be validated") from None
        except OSError:
            raise AddTorrentError("Magnet metadata storage failure") from None
        except (RuntimeError, AddTorrentError) as error:
            # libtorrent may include private tracker details in native errors.
            if "duplicate" in str(error).lower() or "already exists" in str(error).lower():
                raise AddTorrentError("Duplicate torrent") from None
            raise AddTorrentError("Magnet metadata prefetch failed") from None
        except Exception:
            raise AddTorrentError("Magnet metadata could not be validated") from None

        try:
            if not encoded_info:
                raise ValueError("No metadata")
            raw_info = b64decode(encoded_info, validate=True)
            if not 0 < len(raw_info) <= 16 * 1024 * 1024:
                raise ValueError("Invalid metadata length")
            torrent_info = lt.torrent_info(b'd4:info' + raw_info + b'e')
            if str(torrent_info.info_hash()) != torrent_id:
                raise ValueError("Metadata hash mismatch")

            magnet_params = lt.parse_magnet_uri(uri)
            if len(magnet_params.trackers) != len(magnet_params.tracker_tiers):
                raise ValueError("Invalid magnet trackers")
            for tracker, tier in zip(magnet_params.trackers, magnet_params.tracker_tiers):
                torrent_info.add_tracker(tracker, tier)

        except Exception:
            raise AddTorrentError("Magnet metadata could not be validated") from None

        # Preserve Deluge's normal errors once metadata is valid, including
        # duplicates, policy rejections and storage failures.
        return self.torrentmanager.add(
            torrent_info=torrent_info, magnet=uri, options=options
        )
"""


class InstallationError(Exception):
    """The source does not match the pinned, patchable Deluge version."""


def require_count(source: str, marker: str, expected: int, filename: str) -> None:
    count = source.count(marker)
    if count != expected:
        raise InstallationError(
            f"{filename}: expected {expected} occurrence(s) of {marker!r}, found {count}"
        )


def patch_manager(source: str) -> str:
    require_count(source, OPTIONS_LINE, 2, "torrentmanager.py")
    tree = ast.parse(source)
    classes = [
        node for node in tree.body
        if isinstance(node, ast.ClassDef) and node.name == "TorrentManager"
    ]
    if len(classes) != 1:
        raise InstallationError("torrentmanager.py: expected one TorrentManager class")
    if any(
        isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef))
        and node.name == "prefetch_payload_metadata"
        for node in classes[0].body
    ):
        raise InstallationError("torrentmanager.py: prefetch_payload_metadata already exists")
    lines = source.splitlines(keepends=True)
    for name in ("add", "add_async"):
        matches = [
            node for node in classes[0].body
            if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == name
        ]
        if len(matches) != 1:
            raise InstallationError(f"torrentmanager.py: expected one {name} method")
        method = matches[0]
        require_count("".join(lines[method.lineno - 1:method.end_lineno]), OPTIONS_LINE, 1, name)

    source = source.replace(OPTIONS_LINE, OPTIONS_LINE + MANAGER_GUARD)
    lines = source.splitlines(keepends=True)
    # The two guards add lines before the insertion point. Locate it in patched syntax.
    tree = ast.parse(source)
    manager = next(
        node for node in tree.body
        if isinstance(node, ast.ClassDef) and node.name == "TorrentManager"
    )
    add = next(
        node for node in manager.body
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)) and node.name == "add"
    )
    first_line = min((decorator.lineno for decorator in add.decorator_list), default=add.lineno)
    lines.insert(first_line - 1, MANAGER_PREFETCH)
    return patch_restore("".join(lines))


def patch_restore(source: str) -> str:
    """Wrap native adds and Torrent construction, preserving their arguments.

    Work on syntax rather than replacing a pause/resume statement that could
    occur after transfer has already started. Refuse unfamiliar call shapes.
    The production installer still verifies the complete pinned source hash.
    """
    tree = ast.parse(source)
    imports_torrent = any(
        isinstance(node, ast.ImportFrom) and node.module == "deluge.core.torrent"
        and any(alias.name == "Torrent" and alias.asname is None for alias in node.names)
        for node in tree.body
    )
    # The existing pre-add unit fixtures intentionally have no native session or
    # Torrent class. They still exercise the unchanged admission guards.
    if not imports_torrent:
        return source

    lines = source.splitlines(keepends=True)
    offsets = [0]
    for line in lines:
        offsets.append(offsets[-1] + len(line))

    def position(lineno, byte_offset):
        # AST columns are UTF-8 byte offsets, not Python character indices.
        return offsets[lineno - 1] + len(lines[lineno - 1].encode()[:byte_offset].decode())

    replacements = []
    adds = 0
    constructors = 0
    manager = next(node for node in tree.body
                   if isinstance(node, ast.ClassDef) and node.name == "TorrentManager")
    for method in manager.body:
        if not isinstance(method, (ast.FunctionDef, ast.AsyncFunctionDef)):
            continue
        for node in ast.walk(method):
            if not isinstance(node, ast.Call):
                continue
            function = ast.get_source_segment(source, node.func)
            if function in ("self.session.add_torrent", "self.session.async_add_torrent"):
                # The metadata-prefetch helper has no persisted state and must
                # remain upload-only, with its independent admission checks.
                if method.name in ("prefetch_metadata", "prefetch_payload_metadata"):
                    continue
                names = {arg.arg for arg in method.args.args}
                if not {"state", "options"} <= names or len(node.args) != 1 or node.keywords:
                    raise InstallationError("torrentmanager.py: unfamiliar restore add boundary")
                argument = ast.get_source_segment(source, node.args[0])
                replacement = f"guarded_restore_add({function}, {argument}, state, options)"
                adds += 1
            elif function == "Torrent":
                original = ast.get_source_segment(source, node)
                replacement = "restored_torrent(Torrent, " + original[len("Torrent("):]
                constructors += 1
            else:
                continue
            replacements.append((position(node.lineno, node.col_offset),
                                 position(node.end_lineno, node.end_col_offset), replacement))
    if not adds or not constructors:
        raise InstallationError("torrentmanager.py: missing restore boundaries")
    for start, end, replacement in sorted(replacements, reverse=True):
        source = source[:start] + replacement + source[end:]
    # Put imports immediately before the class, after any future imports.
    lines = source.splitlines(keepends=True)
    lines.insert(manager.lineno - 1, "from deluge.core.payload_policy import guarded_restore_add, restored_torrent\n\n")
    return "".join(lines)


def patch_core(source: str) -> str:
    require_count(source, MAGNET_HEADER, 1, "core.py")
    require_count(source, MAGNET_RETURN, 1, "core.py")
    source = source.replace(
        MAGNET_HEADER,
        "    @export\n    @maybe_coroutine\n"
        "    async def add_torrent_magnet(self, uri: str, options: dict) -> str:\n",
    )
    source = source.replace(MAGNET_RETURN, MAGNET_BODY)
    imports = [node for node in ast.parse(source).body if isinstance(node, ast.ImportFrom)]
    has_decorator_import = any(
        any(alias.name == "maybe_coroutine" and alias.asname is None for alias in node.names)
        for node in imports
    )
    if not has_decorator_import:
        base64_imports = [
            node for node in imports
            if node.module == "base64"
            and any(alias.name == "b64decode" and alias.asname is None for alias in node.names)
        ]
        if len(base64_imports) != 1:
            raise InstallationError("core.py: expected one b64decode import")
        lines = source.splitlines(keepends=True)
        lines.insert(base64_imports[0].end_lineno, "from deluge.decorators import maybe_coroutine\n")
        source = "".join(lines)
    return source


def install(core_dir: Path) -> None:
    core_dir = Path(core_dir)
    originals = {}
    for filename, expected in EXPECTED_HASHES.items():
        path = core_dir / filename
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != expected:
            raise InstallationError(
                f"{path}: unpatched SHA256 does not match the pinned source"
            )
        originals[filename] = data.decode("utf-8")

    policy_path = Path(__file__).with_name("policy.py")
    policy = policy_path.read_bytes()
    patched = {
        "torrentmanager.py": patch_manager(originals["torrentmanager.py"]),
        "core.py": patch_core(originals["core.py"]),
    }
    for filename, source in patched.items():
        compile(source, str(core_dir / filename), "exec")
    compile(policy, str(core_dir / "payload_policy.py"), "exec")

    staged = []
    try:
        for filename, data in (
            ("torrentmanager.py", patched["torrentmanager.py"].encode("utf-8")),
            ("core.py", patched["core.py"].encode("utf-8")),
            ("payload_policy.py", policy),
        ):
            destination = core_dir / filename
            fd, temporary = tempfile.mkstemp(prefix=f".{filename}.", dir=core_dir)
            staged.append((Path(temporary), destination))
            with os.fdopen(fd, "wb") as stream:
                stream.write(data)
            mode_source = destination if destination.exists() else policy_path
            os.chmod(temporary, stat.S_IMODE(mode_source.stat().st_mode))
        for temporary, destination in staged:
            os.replace(temporary, destination)
    finally:
        for temporary, _ in staged:
            temporary.unlink(missing_ok=True)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: python3 install.py /path/to/deluge/core", file=sys.stderr)
        return 2
    try:
        install(Path(argv[1]))
    except (InstallationError, OSError, UnicodeError, SyntaxError) as error:
        print(f"payload installer: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
