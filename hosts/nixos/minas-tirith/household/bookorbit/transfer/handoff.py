"""Copy one explicitly approved file; publish atomically without replacing a name."""

import argparse
from contextlib import ExitStack, contextmanager
import hashlib
import os
import re
import stat
import sys


def validate_selection(filename, size, sha256, completed):
    if (
        not filename
        or filename.startswith(".")
        or any(c in filename for c in ("/", "\\"))
        or any(ord(c) < 32 or ord(c) == 127 for c in filename)
        or filename.lower().endswith((".!qb", ".part", ".partial", ".tmp"))
    ):
        raise ValueError("select one non-hidden completed basename, without path components")
    if not completed:
        raise ValueError("explicit completion acknowledgement is required")
    if size <= 0 or not re.fullmatch(r"[0-9a-f]{64}", sha256):
        raise ValueError("positive expected size and lowercase SHA-256 are required")


def snapshot(info):
    return (
        info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns,
        info.st_ctime_ns, info.st_nlink,
    )


@contextmanager
def anonymous_file(dock_fd):
    # Linux O_TMPFILE without O_EXCL permits later publication. No named fallback:
    # a hidden file can still be discovered by a recursive dock consumer.
    if not hasattr(os, "O_TMPFILE"):
        raise RuntimeError("Linux O_TMPFILE is required; no named staging fallback")
    fd = os.open(".", os.O_TMPFILE | os.O_RDWR | os.O_CLOEXEC, 0o600, dir_fd=dock_fd)
    try:
        yield fd
    finally:
        os.close(fd)


def publish_file(fd, dock_fd, filename):
    # linkat via procfs avoids AT_EMPTY_PATH's CAP_DAC_READ_SEARCH requirement.
    # Supplying dst_dir_fd forces Python to use linkat with AT_SYMLINK_FOLLOW.
    # EEXIST (including dangling symlinks) is fatal; never use rename/replace.
    os.link(
        "/proc/self/fd/" + str(fd), filename,
        dst_dir_fd=dock_fd, follow_symlinks=True,
    )


def copy_verified(source_fd, output_fd, size, sha256):
    digest = hashlib.sha256()
    copied = 0
    while True:
        chunk = os.read(source_fd, min(1024 * 1024, size - copied + 1))
        if not chunk:
            break
        copied += len(chunk)
        if copied > size:
            raise ValueError("source exceeds expected size")
        digest.update(chunk)
        pending = memoryview(chunk)
        while pending:
            written = os.write(output_fd, pending)
            if written <= 0:
                raise OSError("short write made no progress")
            pending = pending[written:]
    if copied != size or digest.hexdigest() != sha256:
        raise ValueError("source size or checksum does not match approved file")
    os.fsync(output_fd)
    os.lseek(output_fd, 0, os.SEEK_SET)
    stored = hashlib.sha256()
    while True:
        chunk = os.read(output_fd, 1024 * 1024)
        if not chunk:
            break
        stored.update(chunk)
    if os.fstat(output_fd).st_size != size or stored.hexdigest() != sha256:
        raise ValueError("destination verification failed")


def transfer(source_root, dock_root, filename, size, sha256, completed=False):
    validate_selection(filename, size, sha256, completed)
    with ExitStack() as stack:
        def opened(path, flags, **kwargs):
            fd = os.open(path, flags | os.O_CLOEXEC | os.O_NOFOLLOW, **kwargs)
            stack.callback(os.close, fd)
            return fd

        source_dir = opened(source_root, os.O_RDONLY | os.O_DIRECTORY)
        dock_dir = opened(dock_root, os.O_RDONLY | os.O_DIRECTORY)
        if snapshot(os.fstat(source_dir))[:2] == snapshot(os.fstat(dock_dir))[:2]:
            raise ValueError("source and dock must be distinct directories")
        # NONBLOCK ensures opening a FIFO cannot hang before fstat rejects it.
        source_fd = opened(filename, os.O_RDONLY | os.O_NONBLOCK, dir_fd=source_dir)
        before = os.fstat(source_fd)
        if not stat.S_ISREG(before.st_mode) or before.st_nlink != 1:
            raise ValueError("source must be a regular file with exactly one link")
        if before.st_size != size:
            raise ValueError("source size does not match approved file")
        try:
            os.stat(filename, dir_fd=dock_dir, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise FileExistsError("destination name already exists")
        with anonymous_file(dock_dir) as output_fd:
            copy_verified(source_fd, output_fd, size, sha256)
            if (
                snapshot(os.fstat(source_fd)) != snapshot(before)
                or snapshot(os.stat(filename, dir_fd=source_dir, follow_symlinks=False))
                != snapshot(before)
            ):
                raise ValueError("source changed during transfer")
            os.fchmod(output_fd, 0o640)
            os.fsync(output_fd)
            publish_file(output_fd, dock_dir, filename)
            # If this fails, the complete file may already be visible. Never
            # delete it: a consumer may already have opened or moved it.
            os.fsync(dock_dir)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--file", required=True)
    parser.add_argument("--size", required=True, type=int)
    parser.add_argument("--sha256", required=True)
    parser.add_argument("--completed", action="store_true")
    args = parser.parse_args()
    try:
        transfer("/source", "/dock", args.file, args.size, args.sha256, args.completed)
    except (OSError, ValueError, RuntimeError) as exc:
        print("handoff failed: " + str(exc), file=sys.stderr)
        return 1
    print("Published one verified file to dock; no import was requested.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
