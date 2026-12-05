#!/usr/bin/env python3
"""Check that a damaged local compiler installation is rebuilt from its archive."""
import hashlib
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory


tool = runpy.run_path(str(Path(__file__).parent / 'tools/setup-llvm-mingw.py'))
install = tool['install']
with TemporaryDirectory(prefix='sw-compiler-check-') as temporary:
    base = Path(temporary)
    cache, local = base / 'cache', base / 'Application Support'
    source = base / 'archive-source'
    binaries = source / tool['NAME'] / 'bin'
    binaries.mkdir(parents=True)
    for name in ('clang', 'clang-target-wrapper.sh', 'llvm-dlltool', 'ld.lld'):
        path = binaries / name
        path.write_text('#!/bin/sh\nexit 0\n')
        path.chmod(0o755)
    for target in ('i686', 'x86_64'):
        (binaries / f'{target}-w64-mingw32-clang').symlink_to('clang-target-wrapper.sh')
    cache.mkdir()
    archive = cache / tool['ASSET']
    subprocess.run(['/usr/bin/tar', '-cJf', str(archive), '-C', str(source), tool['NAME']], check=True)
    install.__globals__['DIGEST'] = hashlib.sha256(archive.read_bytes()).hexdigest()
    installed = install(cache, local)
    assert installed == local / tool['NAME'] / 'bin'
    (installed / 'clang-target-wrapper.sh').unlink()
    assert not (installed / 'x86_64-w64-mingw32-clang').exists()
    assert install(cache, local) == installed
    for target in ('i686', 'x86_64'):
        subprocess.run([str(installed / f'{target}-w64-mingw32-clang')], check=True)
    archive.unlink()
    assert install(cache, local) == installed
    assert sorted(item.name for item in local.iterdir()) == [tool['NAME'], f"{tool['NAME']}.lock"]

print('Passed: local LLVM-MinGW installation, missing wrapper recovery and reuse.')
