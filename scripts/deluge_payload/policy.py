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


# Keep this exact set aligned with containment.py in the 702b560 general-client
# manifest. Hostname matching, URL normalization and an "any public tracker"
# test would all widen authorization, including to passkey-bearing endpoints.
PUBLIC_TRACKERS = frozenset({
    "udp://tracker.opentrackr.org:1337/announce",
    "udp://tracker.torrent.eu.org:451",
    "udp://tracker.torrent.eu.org:451/announce",
})
PUBLIC_TRACKER_BYTES = frozenset(url.encode("ascii") for url in PUBLIC_TRACKERS)
MAX_RESTORE_FILES = 512


def restore_reason(info, state):
    """Classify persisted state without treating missing metadata as public.

    Only ``public-incomplete-executable`` authorizes containment. Completion
    here is Deluge's persisted is_finished flag, not an inference from a filename
    or a partial file list. Label plugin state is deliberately never rewritten:
    labels load independently, after the manager restores torrent identities.
    """
    try:
        if state.is_finished is True:
            return "finished"
        if state.is_finished is not False:
            return "unknown-completion"
        if info is None:
            return "unknown-metadata"
        private = info.priv()
        if private is True:
            return "private"
        if private is not False:
            return "unknown-privacy"
        # Persisted trackers include user edits; metadata trackers can include
        # endpoints no longer present in that list. Require BOTH sets to be safe.
        trackers = state.trackers
        if not isinstance(trackers, (list, tuple)) or not trackers:
            return "unknown-trackers"
        if not all(isinstance(t, dict) and isinstance(t.get("url"), str)
                   and t["url"] in PUBLIC_TRACKERS for t in trackers):
            return "unknown-trackers"
        for tracker in info.trackers():
            if not isinstance(tracker.url, str) or tracker.url not in PUBLIC_TRACKERS:
                return "unknown-trackers"
        count = _file_count(info)
        if count > MAX_RESTORE_FILES:
            return "unknown-files"
        files = info.files()
        total_size = 0
        for index in range(count):
            path = files.file_path(index)
            size = files.file_size(index)
            if not isinstance(path, str) or type(size) is not int or size < 0:
                return "unknown-files"
            if len(path.rsplit("/", 1)[-1]) <= 4 or not path.lower().endswith((".exe", ".scr")):
                return "other-payload"
            total_size += size
        if total_size <= 0:
            return "unknown-files"
        if type(state.paused) is not bool or type(state.auto_managed) is not bool:
            return "unknown-state"
        return "public-incomplete-executable"
    except Exception:
        # No exception strings, paths, names, IDs, or tracker URLs reach logs.
        return "unknown-metadata"


def guarded_restore_add(add, params, state, options):
    """Guard the native session boundary, before it can transfer any payload.

    Accept Deluge-style dictionary add parameters. Pause and disable
    queue management in both those parameters and the ordinary persisted state;
    do not reject the add, delete resume data, or replace the torrent identity.
    """
    if state is None:
        return add(params)
    import logging

    info = params.get("ti") if isinstance(params, dict) else None
    reason = restore_reason(info, state)
    if reason == "public-incomplete-executable":
        import libtorrent as lt

        # Missing flags must not turn a confirmed hold into a normal add.
        flags = params.get("flags")
        if not isinstance(flags, int):
            flags = 0
        flags = (flags | lt.torrent_flags.paused) & ~lt.torrent_flags.auto_managed
        # The legacy dictionary binding lets resume data override the flags.
        # Rewrite only the in-memory copy, retaining piece and storage state.
        if "resume_data" in params:
            try:
                resume = lt.bdecode(params["resume_data"])
                if not isinstance(resume, dict):
                    raise ValueError
                tiers = resume.get(b"trackers", [])
                if not isinstance(tiers, list):
                    raise ValueError
                for tier in tiers:
                    if not isinstance(tier, list) or any(
                        not isinstance(url, bytes) or url not in PUBLIC_TRACKER_BYTES for url in tier
                    ):
                        logging.getLogger(__name__).info("Payload restore: unknown-trackers")
                        return add(params)
                resume[b"paused"] = 1
                resume[b"auto_managed"] = 0
                params["resume_data"] = lt.bencode(resume)
            except (ValueError, TypeError, RuntimeError, AttributeError, OverflowError):
                # Never submit corrupt resume bytes. Deluge keeps its separate
                # state copy and the native handle can recheck local pieces.
                logging.getLogger(__name__).warning("Payload restore: invalid-resume-data")
                params.pop("resume_data")
        params["flags"] = flags
        options["add_paused"] = True
        options["auto_managed"] = False
        state.paused = True
        state.auto_managed = False
        state._payload_restore_blocked = True
    if reason not in ("finished", "other-payload", "private"):
        logging.getLogger(__name__).info("Payload restore: %s", reason)
    return add(params)


def restored_torrent(torrent_type, *args, **kwargs):
    """Keep ordinary Torrent objects/events, with a sticky per-restore guard.

    The native paused/auto_managed fields persist through Deluge's normal state
    writer. The marker need not be serialized: every restart classifies metadata
    again. A runtime resume or queue-management request cannot undo containment.
    No plugin labels, IDs, file priorities or resume data are removed.
    """
    import inspect

    bound = inspect.signature(torrent_type).bind(*args, **kwargs)
    state = bound.arguments.get("state")
    if not getattr(state, "_payload_restore_blocked", False):
        return torrent_type(*args, **kwargs)

    class ContainedTorrent(torrent_type):
        def resume(self):
            import logging

            logging.getLogger(__name__).info("Payload resume: public-incomplete-executable")
            self.set_auto_managed(False)
            self.pause()
            return False

        def set_auto_managed(self, auto_managed):
            return super().set_auto_managed(False)

    return ContainedTorrent(*args, **kwargs)
