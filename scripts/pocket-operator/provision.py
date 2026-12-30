#!/usr/bin/env python3
"""Run manually as root ON HOST, with htpasswd on a trusted root PATH.

Creates /var/lib/pocket-operator (0700), password (0600), and
/usr/local/etc/traefik/pocket-operator/users (0600), all root:root.
No arguments, credential output, rotation, delivery wiring or service actions.
Existing credentials are verified and reused; a missing hash is recoverable.
Production context: c558ee5ac3378e2d1986f56e9b8ee3ec0d8b8b5f,
hosts/nixos/minas-tirith/manifests/traefik.yaml (file-provider hostPath).
"""

import contextlib
import fcntl
import os
import re
import secrets
import stat
import subprocess
import sys

OWNER = (0, 0)
HASH_NAME = "users"
PASSWORD = re.compile(rb"[A-Za-z0-9_-]{43}\n")
BCRYPT = re.compile(rb"operator:\$2[aby]\$10\$[./A-Za-z0-9]{53}\n")


def check(info, *, directory=False, private=False):
    mode = stat.S_IMODE(info.st_mode)
    valid_type = stat.S_ISDIR if directory else stat.S_ISREG
    if (
        not valid_type(info.st_mode)
        or (info.st_uid, info.st_gid) != OWNER
        or (mode != 0o700 if private else mode & 0o7022)
        or (not directory and (mode != 0o600 or info.st_nlink != 1))
    ):
        raise ValueError("unsafe filesystem metadata")


@contextlib.contextmanager
def directory(path):
    """Walk from / using descriptors; reject symlinks in every component."""
    with contextlib.ExitStack() as stack:
        fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        stack.callback(os.close, fd)
        check(os.fstat(fd), directory=True)
        current = ""
        for part in path.strip("/").split("/"):
            current += "/" + part
            if current == "/usr/local/etc/traefik/pocket-operator":
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            stack.callback(os.close, fd)
            info = os.fstat(fd)
            if current == "/usr/local/etc/traefik":
                # Match the fixed edgar:users file-provider leaf owned by Minas activation.
                if (info.st_uid, info.st_gid, stat.S_IMODE(info.st_mode)) != (1000, 100, 0o755):
                    raise ValueError("unexpected route directory")
            else:
                check(info, directory=True, private=current.endswith("/pocket-operator"))
        yield fd


@contextlib.contextmanager
def private_file(parent, name):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    except FileNotFoundError:
        yield None
        return
    with os.fdopen(fd, "rb") as handle:
        check(os.fstat(handle.fileno()))
        yield handle


def publish(parent, name, data):
    """Publish a complete, synced 0600 file atomically without clobbering."""
    temporary = ".pocket-operator-" + secrets.token_hex(16)
    fd = os.open(
        temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
        0o600, dir_fd=parent,
    )
    try:
        with os.fdopen(fd, "wb") as handle:
            os.fchown(handle.fileno(), *OWNER)
            os.fchmod(handle.fileno(), 0o600)
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        # link is an atomic create-if-absent; even a dangling symlink blocks it.
        os.link(temporary, name, src_dir_fd=parent, dst_dir_fd=parent,
                follow_symlinks=False)
    finally:
        os.unlink(temporary, dir_fd=parent)
        os.fsync(parent)


def htpasswd(arguments, password, *, pass_fds=()):
    result = subprocess.run(
        ["htpasswd", *arguments], input=password, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, pass_fds=pass_fds, timeout=30, check=False,
    )
    if result.returncode:
        # Neither tool diagnostics nor exception representations may expose data.
        raise ValueError("htpasswd failed")
    return result.stdout


def provision(state_parent, hash_parent):
    check(os.fstat(state_parent), directory=True)
    check(os.fstat(hash_parent), directory=True)
    try:
        os.mkdir("pocket-operator", 0o700, dir_fd=state_parent)
        os.fsync(state_parent)
    except FileExistsError:
        pass
    fd = os.open("pocket-operator", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                 dir_fd=state_parent)
    try:
        check(os.fstat(fd), directory=True, private=True)
        # Lock the directory inode, avoiding a separate lock-file trust boundary.
        fcntl.flock(fd, fcntl.LOCK_EX)
        with private_file(hash_parent, HASH_NAME) as hashed:
            if hashed is not None and not BCRYPT.fullmatch(hashed.read(1024)):
                raise ValueError("invalid hash file")
            with private_file(fd, "password") as stored:
                password = None if stored is None else stored.read(1024)
            if password is None:
                if hashed is not None:
                    raise ValueError("hash exists without password; refusing rotation")
                password = secrets.token_urlsafe(32).encode("ascii") + b"\n"
                publish(fd, "password", password)
            if not PASSWORD.fullmatch(password):
                raise ValueError("invalid password file")
            if hashed is not None:
                # Linux /proc preserves the checked inode across subprocess exec.
                htpasswd(["-vi", f"/proc/self/fd/{hashed.fileno()}", "operator"],
                         password, pass_fds=(hashed.fileno(),))
                return
            output = htpasswd(["-niB", "-C", "10", "operator"], password)
            # Apache htpasswd -n adds a blank line after the entry.
            output = output.rstrip(b"\n") + b"\n"
            if not BCRYPT.fullmatch(output):
                raise ValueError("invalid htpasswd output")
            publish(hash_parent, HASH_NAME, output)
    finally:
        os.close(fd)


def main():
    try:
        if os.geteuid() != 0 or len(sys.argv) != 1:
            raise ValueError("root invocation without arguments required")
        old_umask = os.umask(0o077)
        try:
            with directory("/var/lib") as state, directory("/usr/local/etc/traefik/pocket-operator") as hashes:
                provision(state, hashes)
        finally:
            os.umask(old_umask)
    except (OSError, ValueError, subprocess.SubprocessError):
        print("Pocket operator provisioning failed; check prerequisites and private file metadata.",
              file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
