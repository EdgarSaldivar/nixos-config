#!/usr/bin/env python3
"""Harden only the stopped SeerrAI config copy; never touch the old Seerr tree."""
import argparse
import json
import os
from pathlib import Path
import stat
import sys
import tempfile

CONFIG = Path("/usr/local/etc/seerrai")
OLD_CONFIG = Path("/usr/local/etc/docker-overseer")
DISABLED = {
    ("enabled",): False,
    ("autoApprove", "enabled"): False,
    ("agent", "autoRun"): False,
    ("catchNew", "enabled"): False,
    ("replaceFailed",): False,
    ("searchAfterArr",): False,
    ("downloadCheck", "mode"): "off",
    ("stepDown", "enabled"): False,
    ("archiveOrg", "enabled"): False,
}


def harden(settings):
    if not isinstance(settings, dict) or not isinstance(settings.get("plex"), dict):
        raise ValueError("settings.json must be a Seerr object with Plex settings")
    result = json.loads(json.dumps(settings))
    backfill = result.setdefault("backfill", {})
    if not isinstance(backfill, dict):
        raise ValueError("backfill must be an object")
    for path, value in DISABLED.items():
        target = backfill
        for key in path[:-1]:
            target = target.setdefault(key, {})
            if not isinstance(target, dict):
                raise ValueError("backfill." + ".".join(path[:-1]) + " must be an object")
        target[path[-1]] = value
    return result


def verify(settings):
    if harden(settings) != settings:
        raise ValueError("copied settings have enabled or missing safe Backfill overrides")


def check_isolated_tree(root):
    """Reject links that could make the copy share writable files with Seerr."""
    if root.is_symlink() or not root.is_dir():
        raise ValueError("SeerrAI config must be a real directory")
    for directory, dirs, files in os.walk(root, followlinks=False):
        for name in dirs + files:
            path = Path(directory) / name
            info = path.lstat()
            if stat.S_ISLNK(info.st_mode):
                raise ValueError(f"config copy contains symlink: {path}")
            if stat.S_ISREG(info.st_mode) and info.st_nlink != 1:
                raise ValueError(f"config copy contains hardlinked file: {path}")


def config_file():
    if CONFIG.is_symlink() or not CONFIG.is_dir() or CONFIG.resolve() == OLD_CONFIG:
        raise ValueError("/usr/local/etc/seerrai must be a separate existing directory, not a symlink")
    check_isolated_tree(CONFIG)
    path = CONFIG / "settings.json"
    if path.is_symlink() or not path.is_file():
        raise ValueError("copied settings.json must be a regular file, not a symlink")
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("check", "harden"))
    args = parser.parse_args()
    try:
        path = config_file()
        settings = json.loads(path.read_text(encoding="utf-8"))
        if args.command == "check":
            verify(settings)
            print("copied settings explicitly disable Backfill and its automatic actions")
            return 0
        prepared = harden(settings)
        original_stat = path.stat()
        mode = stat.S_IMODE(original_stat.st_mode)
        fd, name = tempfile.mkstemp(prefix=".settings-seerrai-", dir=CONFIG)
        try:
            os.fchmod(fd, mode)
            os.fchown(fd, original_stat.st_uid, original_stat.st_gid)
            with os.fdopen(fd, "w", encoding="utf-8") as out:
                json.dump(prepared, out, indent=2, ensure_ascii=False)
                out.write("\n")
                out.flush()
                os.fsync(out.fileno())
            os.replace(name, path)
        finally:
            if os.path.exists(name):
                os.unlink(name)
        print("hardened copied settings; old Seerr config was not opened")
        return 0
    except (OSError, ValueError, json.JSONDecodeError) as exc:
        print(f"BLOCKER settings: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
