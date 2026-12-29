"""Offline filename checks for a libtorrent 2.x torrent before Deluge adds it.

This module deliberately inspects metadata only. A successful validation returns
``None``; a rejection raises ``ValueError`` with a fixed, path-free message.
"""

import re
import unicodedata


_EXECUTABLE_SUFFIXES = frozenset(
    {
        "exe", "scr", "bat", "cmd", "com", "ps1", "msi", "lnk", "pif", "vbs", "js", "hta",
        "sh", "bash", "zsh", "desktop", "appimage", "run", "command", "app", "pkg",
    }
)
_WINDOWS_DEVICES = frozenset({"con", "prn", "aux", "nul"})
_SFX_MARKER = re.compile(
    r"(?<![a-z0-9])self[. _-]*extract(?:ing|or)?(?![a-z0-9])",
    re.IGNORECASE,
)


def _check_path(path):
    if not isinstance(path, str) or not path or "\\" in path:
        raise ValueError("unsafe payload path")
    if path.startswith("/"):
        raise ValueError("unsafe payload path")

    for component in path.split("/"):
        if (
            not component
            or component in (".", "..")
            or component[0].isspace()
            or component[-1].isspace()
            or component != component.rstrip(" .")
            or any(char in '<>:"|?*' or unicodedata.category(char) in {"Cc", "Cf", "Cs"}
                   for char in component)
        ):
            raise ValueError("unsafe payload path")

        lowered = component.casefold()
        if lowered.split(".", 1)[0] in _WINDOWS_DEVICES or re.fullmatch(
            r"(?:com|lpt)[1-9]", lowered.split(".", 1)[0]
        ):
            raise ValueError("unsafe payload path")

        # Check executable extensions and suspicious embedded suffixes, so an executable hidden inside an
        # archive-looking name (or before a space) cannot evade the guard.
        if lowered.rsplit(".", 1)[-1] in _EXECUTABLE_SUFFIXES and "." in lowered:
            raise ValueError("executable payload")
        # Do not confuse a release website or "Run" episode title with a
        # terminal .com or .run launcher.
        if any(part.strip().casefold() in {"exe", "scr", "bat", "cmd", "ps1", "msi", "lnk", "pif",
                                           "vbs", "js", "hta", "sh", "desktop", "appimage"}
               for part in component.split(".")[1:-1]):
            raise ValueError("executable payload")
        if _SFX_MARKER.search(component) or lowered.endswith((".sfx", ".sfx.7z", ".sfx.zip", ".sfx.rar")):
            raise ValueError("self-extracting payload")


def _file_count(info):
    try:
        count = info.num_files()
    except Exception:
        raise ValueError("invalid torrent metadata") from None
    if isinstance(count, bool) or not isinstance(count, int) or count <= 0:
        raise ValueError("invalid torrent metadata")
    return count


def _mapped_paths(options, count):
    if "mapped_files" not in options:
        return ()
    mapped = options["mapped_files"]
    if isinstance(mapped, (list, tuple)):
        if len(mapped) != count:
            raise ValueError("invalid torrent metadata")
        return mapped
    if not isinstance(mapped, dict):
        raise ValueError("invalid torrent metadata")

    paths = []
    seen = set()
    for key, path in mapped.items():
        if isinstance(key, bool) or not isinstance(key, (int, str)):
            raise ValueError("invalid torrent metadata")
        if isinstance(key, str):
            if not key.isascii() or not key.isdecimal():
                raise ValueError("invalid torrent metadata")
            key = int(key)
        if key < 0 or key >= count or key in seen:
            raise ValueError("invalid torrent metadata")
        seen.add(key)
        paths.append(path)
    return paths


def validate_payload(info, options):
    """Reject unsafe paths in all original and mapped torrent file metadata.

    ``options`` is a Deluge-style dict. ``mapped_files`` may be an index-to-path
    dict or a full sequence of paths; ``name`` is an optional torrent name.
    File priorities do not affect validation, including for skipped files.
    """
    if not isinstance(options, dict):
        raise ValueError("invalid torrent metadata")

    try:
        name = info.name()
        files = info.files()
    except Exception:
        raise ValueError("invalid torrent metadata") from None
    if not isinstance(name, str) or "/" in name:
        raise ValueError("unsafe payload path")
    _check_path(name)
    # Deluge TorrentOptions defaults to an empty override for ordinary adds.
    if options.get("name", "") != "":
        if not isinstance(options["name"], str) or "/" in options["name"]:
            raise ValueError("unsafe payload path")
        _check_path(options["name"])

    count = _file_count(info)
    for index in range(count):
        try:
            path = files.file_path(index)
            size = files.file_size(index)
        except Exception:
            raise ValueError("invalid torrent metadata") from None
        if isinstance(size, bool) or not isinstance(size, int) or size < 0:
            raise ValueError("invalid torrent metadata")
        _check_path(path)

    for path in _mapped_paths(options, count):
        _check_path(path)
