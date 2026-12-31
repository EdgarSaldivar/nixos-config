#!/usr/bin/env python3
"""Render JSON Docker argv for a synthetic, offline SeerrAI rehearsal only."""

import argparse
import ast
import json
from pathlib import Path
import re
import stat
import sys

HERE = Path(__file__).resolve().parent
FIXTURES = HERE / "fixtures"
BUILD = HERE.parent / "build.py"
MARKER = b"SeerrAI disposable synthetic fixture v1\n"
SETTINGS = {
    "main": {"mediaServerType": 4},
    "plex": {},
    "radarr": [],
    "sonarr": [],
    "backfill": {
        "enabled": False,
        "autoApprove": {"enabled": False},
        "agent": {"autoRun": False},
        "catchNew": {"enabled": False},
        "replaceFailed": False,
        "searchAfterArr": False,
        "downloadCheck": {"mode": "off"},
        "stepDown": {"enabled": False},
        "archiveOrg": {"enabled": False},
    },
}
EXPECTED_FILES = {
    "SYNTHETIC_ONLY": MARKER,
    "settings.json": (json.dumps(SETTINGS, indent=2) + "\n").encode("utf-8"),
}


def pinned_image():
    """Read a literal pin without importing/executing the sibling builder."""
    tree = ast.parse(BUILD.read_text(encoding="utf-8"))
    values = [
        node.value
        for node in tree.body
        if isinstance(node, ast.Assign)
        and any(isinstance(target, ast.Name) and target.id == "NEW_IMAGE"
                for target in node.targets)
    ]
    if len(values) != 1 or not isinstance(values[0], ast.Constant):
        raise ValueError("build.py must define one literal NEW_IMAGE pin")
    image = values[0].value
    if not isinstance(image, str) or not re.fullmatch(
        r"ghcr\.io/corruptmods/seerr-ai:[A-Za-z0-9_.-]+@sha256:[0-9a-f]{64}", image
    ):
        raise ValueError("build.py NEW_IMAGE must be a digest-pinned SeerrAI image")
    return image


def validate_fixture(directory):
    """Accept only exact, unlinked synthetic seeds in this rehearsal's fixtures."""
    directory = Path(directory)
    if not directory.is_absolute():
        directory = Path.cwd() / directory
    if ".." in directory.parts or directory.parent != FIXTURES:
        raise ValueError("fixture must be a direct child of rehearsal/fixtures")
    # Docker's mount grammar has its own separators, even with a JSON argv list.
    if any(char in str(directory) for char in ',\n\r\x00'):
        raise ValueError("fixture path contains a mount separator or control character")
    for component in reversed((directory, *directory.parents)):
        if not stat.S_ISDIR(component.lstat().st_mode):
            raise ValueError("fixture and its ancestors must be real directories, without symlinks")
    if {child.name for child in directory.iterdir()} != set(EXPECTED_FILES):
        raise ValueError("fixture must contain only SYNTHETIC_ONLY and settings.json")
    for name, expected in EXPECTED_FILES.items():
        path = directory / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("fixture files must be regular files without symlinks or hardlinks")
        if info.st_size != len(expected) or path.read_bytes() != expected:
            raise ValueError("fixture bytes differ from the secret-free synthetic seed")
    return directory


def render(fixture_dir):
    directory = validate_fixture(fixture_dir)
    return [
        "docker", "run", "--rm", "--restart=no", "--pull=never",
        "--network=none", "--user=1000:1000", "--read-only",
        "--cap-drop=ALL", "--security-opt=no-new-privileges=true",
        "--ipc=private", "--shm-size=16m", "--pids-limit=128",
        "--cpus=1", "--memory=1g", "--memory-swap=1g",
        "--ulimit=nofile=1024:1024", "--ulimit=core=0:0",
        "--stop-timeout=10", "--no-healthcheck", "--log-driver=none",
        "--tmpfs=/app/config:rw,noexec,nosuid,nodev,size=64m,uid=1000,gid=1000,mode=0700",
        "--tmpfs=/tmp:rw,noexec,nosuid,nodev,size=64m,uid=1000,gid=1000,mode=0700",
        "--mount",
        f"type=bind,source={directory},target=/rehearsal-fixture,readonly",
        "--workdir=/app", "--entrypoint=/bin/sh",
        pinned_image(), "-c",
        "cp /rehearsal-fixture/settings.json /app/config/settings.json && exec node dist/index.js",
    ]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fixture-dir", type=Path, required=True,
                        help="dedicated synthetic seed directly under rehearsal/fixtures")
    args = parser.parse_args(argv)
    try:
        result = render(args.fixture_dir)
    except (OSError, ValueError, SyntaxError):
        # Never echo file contents, paths supplied by mistake, or parser source.
        print("BLOCKER: invalid synthetic fixture or sibling image pin", file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
