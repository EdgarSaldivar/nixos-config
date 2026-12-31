#!/usr/bin/env python3
"""Offline, pinned Seerr -> SeerrAI staged manifests. Never delivers them."""
import argparse
import hashlib
from pathlib import Path
import re
import sys

SOURCE = Path(__file__).resolve().parent / "overseerr-source.yaml"
SOURCE_SHA256 = "7a928e22c8d04ae0c9530ddc054afb3128bac63d32ec3c8380d784b249657d18"
OLD_IMAGE = "ghcr.io/seerr-team/seerr:v3.4.1@sha256:f4768de5f616248d723e05891f3345a1402123775d03bf0890dbfedc0831bda1"
NEW_IMAGE = "ghcr.io/corruptmods/seerr-ai:2026.12.27.1@sha256:00ad55d3862352f44c077525e4c6a9c67f1d9860198e5f4beb4f520448c45033"
OLD_CONFIG = "/usr/local/etc/docker-overseer"
NEW_CONFIG = "/usr/local/etc/seerrai"
HEADER = """# OFFLINE CANDIDATE ONLY. Do not put this file in the k3s delivery catalog.
# Derived from 5c442658:hosts/nixos/minas-tirith/manifests/overseerr.yaml.
# Keep installed basename minas-overseerr.yaml, Deployment/Service identities,
# selector app: overseerr, hostPort 5055, and the existing Plex/maintainerr routes.
# Use a stopped copy of the old config at /usr/local/etc/seerrai. Never mount
# /usr/local/etc/docker-overseer into SeerrAI: its migrations are one-way.
# Image is the exact digest used by the archived Option A trial.
"""
FREEZE_HEADER = """# OFFLINE SEERR FREEZE CANDIDATE ONLY. Do not put this file in the k3s delivery catalog.
# Use only as the existing minas-overseerr.yaml AddOn in a separate reviewed,
# master-only Pelargir stage. Zero replicas must be durable before copying state.
"""
STAGING_HEADER = """# OFFLINE SEERRAI STAGING CANDIDATE ONLY. Do not put this file in the k3s delivery catalog.
# Use only as the existing minas-overseerr.yaml AddOn in a separate reviewed,
# master-only Pelargir stage. Keep zero replicas until the stopped copy is ready.
"""
REPLICAS_ONE = "  replicas: 1\n"
REPLICAS_ZERO = "  replicas: 0\n"


def render(raw: bytes, stage: str = "start") -> str:
    if stage not in ("freeze", "staging", "start"):
        raise ValueError(f"unknown stage: {stage}")
    if hashlib.sha256(raw).hexdigest() != SOURCE_SHA256:
        raise ValueError("source SHA256 differs from 5c442658 overseerr.yaml; review changes before regenerating")
    source = raw.decode("utf-8")
    if source.count("\n---\n") != 2:
        raise ValueError("expected exactly Deployment and two Services")
    if source.count(REPLICAS_ONE) != 1 or "type: Recreate" not in source:
        raise ValueError("expected one single-writer Deployment with one replica")
    if stage == "freeze":
        return FREEZE_HEADER + source.replace(REPLICAS_ONE, REPLICAS_ZERO, 1)
    # The source's historical Seerr runtime comments do not describe SeerrAI.
    body = re.sub(r"(?m)^\s*#.*\n", "", source)
    body = re.sub(r"\n{3,}", "\n\n", body).lstrip("\n")
    for old in (OLD_IMAGE, OLD_CONFIG):
        if body.count(old) != 1:
            raise ValueError(f"expected one manifest occurrence of {old}")
    body = body.replace(OLD_IMAGE, NEW_IMAGE).replace(OLD_CONFIG, NEW_CONFIG)
    if stage == "staging":
        return STAGING_HEADER + body.replace(REPLICAS_ONE, REPLICAS_ZERO, 1)
    return HEADER + body


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source", type=Path, default=SOURCE)
    parser.add_argument("--stage", choices=("freeze", "staging", "start"), default="start")
    parser.add_argument("--check", type=Path, help="compare an existing candidate without writing")
    args = parser.parse_args()
    try:
        result = render(args.source.read_bytes(), args.stage)
        if args.check:
            if args.check.read_text(encoding="utf-8") != result:
                raise ValueError("candidate differs from deterministic render")
            print(f"{args.stage} candidate matches pinned source")
        else:
            sys.stdout.write(result)
    except (OSError, UnicodeError, ValueError) as exc:
        print(f"BLOCKER manifest: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
