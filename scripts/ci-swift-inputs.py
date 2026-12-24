#!/usr/bin/env python3
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys

ROOT = Path.cwd()
BUILD = ROOT / '.build'
MANIFEST = BUILD / 'ci-inputs.json'


def inputs():
    paths = subprocess.check_output(['git', 'ls-files', '-z', '--', 'Sources', 'Tests', 'Package.swift', 'Package.resolved']).split(b'\0')
    return sorted(os.fsdecode(path) for path in paths if path)


def digest_of(fd):
    digest = hashlib.sha256()
    while chunk := os.read(fd, 1024 * 1024):
        digest.update(chunk)
    return digest.hexdigest()


def new_mtime(result, restore):
    """The mtime to set: the cached build's for identical content and mode, otherwise one that
    differs from it, so a changed file is never mistaken for the one that was built."""
    if result['sha256'] == restore['sha256'] and result['mode'] == restore['mode']:
        return restore['mtime_ns']
    if result['mtime_ns'] == restore['mtime_ns']:
        return result['mtime_ns'] + 1_000_000_000
    return None


def inspect_windows(path, restore=None):
    # No openat, O_NOFOLLOW or utime on a descriptor on Windows: refuse links (symlinks and
    # junctions) in every component, then work by path. The checkout is not changed concurrently.
    try:
        current = ROOT
        for part in path.split('/'):
            current = current / part
            info = os.lstat(current)
            if stat.S_ISLNK(info.st_mode) or getattr(info, 'st_file_attributes', 0) & 0x400:
                return None
        if not stat.S_ISREG(info.st_mode):
            return None
        fd = os.open(current, os.O_RDONLY | os.O_BINARY)
        try:
            result = {'sha256': digest_of(fd), 'mode': stat.S_IMODE(info.st_mode), 'mtime_ns': info.st_mtime_ns}
        finally:
            os.close(fd)
        if restore and (mtime := new_mtime(result, restore)) is not None:
            os.utime(current, ns=(info.st_atime_ns, mtime))
        return result
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        return None


def inspect(path, restore=None):
    if os.name == 'nt':
        return inspect_windows(path, restore)
    parts = path.split('/')
    parent = os.open(ROOT, os.O_RDONLY | os.O_DIRECTORY)
    try:
        for part in parts[:-1]:
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
            os.close(parent)
            parent = child
        fd = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        try:
            info = os.fstat(fd)
            if not stat.S_ISREG(info.st_mode):
                return None
            result = {'sha256': digest_of(fd), 'mode': stat.S_IMODE(info.st_mode), 'mtime_ns': info.st_mtime_ns}
            if restore and (mtime := new_mtime(result, restore)) is not None:
                os.utime(fd, ns=(info.st_atime_ns, mtime))
            return result
        finally:
            os.close(fd)
    except (OSError, ValueError, KeyError, TypeError, OverflowError):
        return None
    finally:
        os.close(parent)


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ('save', 'restore'):
        sys.exit('usage: ci-swift-inputs.py save|restore')
    paths = inputs()
    if sys.argv[1] == 'save':
        records = {path: inspect(path) for path in paths}
        BUILD.mkdir(exist_ok=True)
        MANIFEST.write_text(json.dumps(records, sort_keys=True))
        return
    try:
        records = json.loads(MANIFEST.read_text())
        if not isinstance(records, dict) or set(records) != set(paths):
            return
        for record in records.values():
            if not isinstance(record, dict) or not isinstance(record.get('mtime_ns'), int) or not isinstance(record.get('mode'), int) or not isinstance(record.get('sha256'), str):
                return
        for path in paths:
            inspect(path, records[path])
    except (ValueError, OSError):
        return


if __name__ == '__main__':
    main()
