#!/usr/bin/env python3
"""Install the pinned LLVM-MinGW toolchain on the local Mac."""
import fcntl
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


TAG = '20261020'
NAME = f'llvm-mingw-{TAG}-ucrt-macos-universal'
ASSET = f'{NAME}.tar.xz'
DIGEST = 'e9c13e4ede38e715003ffc674d4d00a1088df8235439d1f0c16188ff0704c17e'
URL = f'https://github.com/mstorsjo/llvm-mingw/releases/download/{TAG}/{ASSET}'


def verified_archive(path):
    checksum = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            checksum.update(block)
    return checksum.hexdigest() == DIGEST


def complete(toolchain):
    binaries = toolchain / 'bin'
    return all(os.access(binaries / name, os.X_OK) and (binaries / name).is_file()
               for name in ('clang', 'clang-target-wrapper.sh', 'i686-w64-mingw32-clang',
                            'x86_64-w64-mingw32-clang', 'llvm-dlltool', 'ld.lld'))


def install(cache, root):
    root.mkdir(parents=True, exist_ok=True)
    destination = root / NAME
    # Two installers can share this toolchain even when their Wine prefixes differ.
    with (root / f'{NAME}.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if complete(destination):
            return destination / 'bin'
        with TemporaryDirectory(prefix='llvm-mingw-', dir=root) as temporary:
            staging = Path(temporary)
            archive = staging / ASSET
            cached = cache / ASSET
            if cached.is_file():
                shutil.copyfile(cached, archive)
            if not archive.is_file() or not verified_archive(archive):
                subprocess.run(['curl', '--proto', '=https', '-fsSL', '--retry', '3',
                                '-o', str(archive), URL], check=True)
                if not verified_archive(archive):
                    raise ValueError(f'Checksum mismatch for {ASSET}')
            subprocess.run(['/usr/bin/tar', '-xJf', str(archive), '-C', str(staging)], check=True)
            extracted = staging / NAME
            if not complete(extracted):
                raise ValueError(f'The {ASSET} archive did not contain a complete toolchain')
            previous = staging / 'previous'
            if destination.exists() or destination.is_symlink():
                destination.rename(previous)
            try:
                extracted.rename(destination)
            except OSError:
                if previous.exists() or previous.is_symlink():
                    previous.rename(destination)
                raise
        return destination / 'bin'


if __name__ == '__main__':
    try:
        print(install(*map(Path, sys.argv[1:])))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(f'Could not prepare local LLVM-MinGW: {error}')
