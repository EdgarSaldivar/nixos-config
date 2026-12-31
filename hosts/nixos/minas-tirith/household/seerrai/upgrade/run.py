#!/usr/bin/env python3
"""Disposable, offline Seerr -> SeerrAI SQLite migration smoke test."""

import argparse
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import build  # noqa: E402  (sibling's pinned image contract)
import settings as safe_settings  # noqa: E402

DB_RELATIVE = Path("db/db.sqlite3")
STATUS_PATH = "/api/v1/status"
FIXTURE = {
    "user": 91001,
    "movie_media": 91002,
    "tv_media": 91003,
    "movie_request": 91004,
    "tv_request": 91005,
}


def docker(socket_path, *args, timeout=30):
    result = subprocess.run(
        ["docker", "--host", "unix://" + str(socket_path), *args],
        text=True, capture_output=True, timeout=timeout, check=False,
        env=docker_env(),
    )
    if result.returncode:
        raise RuntimeError(f"docker {args[0]} failed: {result.stderr.strip()}")
    return result.stdout.strip()


def docker_env():
    environment = os.environ.copy()
    environment.pop("DOCKER_CONTEXT", None)
    environment.pop("DOCKER_HOST", None)
    return environment


def image_preflight(socket_path):
    for image in (build.OLD_IMAGE, build.NEW_IMAGE):
        found = docker(socket_path, "image", "inspect", "--format", "{{.Id}}", image)
        if not found.startswith("sha256:"):
            raise RuntimeError(f"local image inspect did not return an ID: {image}")


def status(socket_path, name):
    # Executed inside the container's own network namespace. No host port exists.
    script = ("fetch('http://127.0.0.1:5055" + STATUS_PATH + "',{signal:AbortSignal.timeout(15000)})"
              ".then(async r=>{if(!r.ok)process.exit(2);"
              "const j=await r.json();if(!j||typeof j!=='object')process.exit(3);"
              "console.log(JSON.stringify(j))})"
              ".catch(()=>process.exit(4))")
    raw = docker(socket_path, "exec", "--user", "1000:1000", name,
                 "node", "-e", script, timeout=18)
    return json.loads(raw)


def wait_status(socket_path, name, seconds):
    deadline = time.monotonic() + seconds
    last = "no response"
    while time.monotonic() < deadline:
        try:
            return status(socket_path, name)
        except (RuntimeError, subprocess.TimeoutExpired, json.JSONDecodeError) as exc:
            last = str(exc)
        time.sleep(min(2, max(0, deadline - time.monotonic())))
    raise RuntimeError(f"internal status did not become ready within {seconds}s: {last}")


def start(socket_path, image, config, name):
    docker(socket_path, "run", "--detach", "--name", name, "--pull", "never",
           "--network", "none", "--user", "1000:1000", "--cap-drop", "ALL",
           "--security-opt", "no-new-privileges", "--pids-limit", "256",
           "--init", "--read-only", "--memory=1g", "--cpus=1", "--entrypoint=node",
           "--mount", f"type=bind,src={config},dst=/app/config",
           "--tmpfs", "/app/config/logs:uid=1000,gid=1000,mode=0700,size=32m",
           "--tmpfs", "/tmp:uid=1000,gid=1000,mode=1777,size=64m", image, "dist/index.js")


def stop(socket_path, name):
    docker(socket_path, "stop", "--time", "30", name, timeout=40)
    exit_code = docker(socket_path, "inspect", "--format", "{{.State.ExitCode}}", name)
    if exit_code not in {"0", "143"}:
        raise RuntimeError(f"{name} unexpected stop code {exit_code}")


def columns(db, table):
    available = {row[1]: row for row in db.execute(f'PRAGMA table_info("{table}")')}
    if not available:
        raise RuntimeError(f"old image did not create expected SQLite table {table}")
    return available


def insert(db, table, values):
    schema = columns(db, table)
    missing = set(values) - set(schema)
    if missing:
        raise RuntimeError(f"{table} lacks expected columns: {sorted(missing)}")
    required = [name for name, row in schema.items()
                if row[3] and row[4] is None and name not in values and not row[5]]
    if required:
        raise RuntimeError(f"{table} has unmapped required columns: {required}")
    names = list(values)
    sql = (f'INSERT INTO "{table}" (' + ", ".join(f'"{n}"' for n in names)
           + ") VALUES (" + ", ".join("?" for _ in names) + ")")
    db.execute(sql, tuple(values.values()))


def seed(db_path):
    if not db_path.is_file():
        raise RuntimeError(f"old image did not create {DB_RELATIVE}")
    with closing(sqlite3.connect(db_path)) as db, db:
        db.execute("PRAGMA foreign_keys=ON")
        seed_db(db)
    return fixture_rows(db_path)


def seed_db(db):
    db.execute("BEGIN IMMEDIATE")
    now = "2026-01-01 00:00:00.000"
    insert(db, "user", {"id": FIXTURE["user"], "email": "fixture@example.invalid",
                        "avatar": "", "username": "synthetic-user", "userType": 2,
                        "permissions": 0, "createdAt": now, "updatedAt": now})
    for kind, ident, tmdb in (("movie", FIXTURE["movie_media"], 990001),
                              ("tv", FIXTURE["tv_media"], 990002)):
        insert(db, "media", {"id": ident, "mediaType": kind, "tmdbId": tmdb,
                              "status": 1, "createdAt": now, "updatedAt": now})
    for kind, ident, media in (("movie", FIXTURE["movie_request"], FIXTURE["movie_media"]),
                               ("tv", FIXTURE["tv_request"], FIXTURE["tv_media"])):
        insert(db, "media_request", {"id": ident, "status": 1, "type": kind,
                                      "is4k": 0, "mediaId": media,
                                      "requestedById": FIXTURE["user"],
                                      "createdAt": now, "updatedAt": now})
    insert(db, "season_request", {"id": 91006, "seasonNumber": 1,
                                   "requestId": FIXTURE["tv_request"],
                                   "createdAt": now, "updatedAt": now})
    if db.execute("PRAGMA foreign_key_check").fetchone():
        raise RuntimeError("synthetic rows violate SQLite foreign keys")


def fixture_rows(db_path):
    with closing(sqlite3.connect(db_path.as_uri()+"?mode=ro", uri=True)) as db:
        return fixture_rows_db(db)


def fixture_rows_db(db):
    rows = db.execute(
        'SELECT r.id, r.type, r.mediaId, r.requestedById, m.mediaType, u.username '
        'FROM "media_request" r JOIN "media" m ON m.id=r.mediaId '
        'JOIN "user" u ON u.id=r.requestedById WHERE r.id IN (?, ?) ORDER BY r.id',
        (FIXTURE["movie_request"], FIXTURE["tv_request"]),
    ).fetchall()
    expected = [
        (FIXTURE["movie_request"], "movie", FIXTURE["movie_media"],
         FIXTURE["user"], "movie", "synthetic-user"),
        (FIXTURE["tv_request"], "tv", FIXTURE["tv_media"],
         FIXTURE["user"], "tv", "synthetic-user"),
    ]
    season = db.execute("SELECT seasonNumber, requestId FROM season_request WHERE id=91006").fetchall()
    if season != [(1, FIXTURE["tv_request"])]:
        raise RuntimeError("synthetic season association changed")
    if rows != expected:
        raise RuntimeError(f"synthetic request IDs or ownership changed: {rows}")
    if db.execute("PRAGMA integrity_check").fetchone() != ("ok",):
        raise RuntimeError("SQLite integrity check failed")
    return rows


def tree_digest(root):
    digest = hashlib.sha256()
    for path in sorted(root.rglob("*")):
        if path.is_symlink():
            raise RuntimeError(f"unexpected symlink in synthetic tree: {path}")
        if path.is_file():
            digest.update(str(path.relative_to(root)).encode() + b"\0")
            digest.update(path.read_bytes())
    return digest.hexdigest()


def check_backfill(config):
    data = json.loads((config / "settings.json").read_text(encoding="utf-8"))
    if data.get("main", {}).get("mediaServerType") != 4:
        raise RuntimeError("synthetic main.mediaServerType changed")
    safe_settings.verify(data)


def run(socket_path, ready_seconds):
    if not socket_path.is_socket():
        raise RuntimeError(f"local Unix Docker socket not found: {socket_path}")
    image_preflight(socket_path)
    with tempfile.TemporaryDirectory(prefix="seerrai-synthetic-") as scratch:
        root = Path(scratch)
        old, upgraded = root / "old", root / "upgraded"
        old.mkdir(mode=0o700)
        old.chmod(0o700)
        initial = safe_settings.harden({"main": {"mediaServerType": 4}, "plex": {}, "radarr": [], "sonarr": []})
        setting_file = old / "settings.json"
        setting_file.write_text(json.dumps(initial) + "\n", encoding="utf-8")
        setting_file.chmod(0o600)  # Synthetic file; the container UID must be able to update it.
        name = "seerrai-synthetic-" + uuid.uuid4().hex[:12]
        try:
            start(socket_path, build.OLD_IMAGE, old, name)
            wait_status(socket_path, name, ready_seconds)
            stop(socket_path, name)
            seeded = seed(old / DB_RELATIVE)
            check_backfill(old)
            before = tree_digest(old)
            shutil.copytree(old, upgraded, symlinks=False)
            upgraded.chmod(0o700)
            if tree_digest(upgraded) != before:
                raise RuntimeError("stopped clone differs from original")
            start(socket_path, build.NEW_IMAGE, upgraded, name + "-new")
            wait_status(socket_path, name + "-new", ready_seconds)
            stop(socket_path, name + "-new")
            check_backfill(upgraded)
            if fixture_rows(upgraded / DB_RELATIVE) != seeded:
                raise RuntimeError("upgraded request rows differ")
            if tree_digest(old) != before or fixture_rows(old / DB_RELATIVE) != seeded:
                raise RuntimeError("original stopped tree changed during upgrade")
            print("PASS: internal status, disabled Backfill, synthetic IDs/ownership, unchanged original")
        finally:
            for container in (name + "-new", name):
                # Cleanup is local and limited to names created by this invocation.
                subprocess.run(["docker", "--host", "unix://" + str(socket_path),
                                "rm", "--force", container], capture_output=True,
                               text=True, timeout=20, check=False, env=docker_env())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--docker-socket", type=Path, default=Path("/var/run/docker.sock"))
    parser.add_argument("--ready-seconds", type=int, default=120)
    args = parser.parse_args()
    try:
        if args.ready_seconds < 1 or args.ready_seconds > 600:
            raise ValueError("--ready-seconds must be 1..600")
        run(args.docker_socket, args.ready_seconds)
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired,
            sqlite3.Error) as exc:
        print(f"BLOCKER synthetic upgrade: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
