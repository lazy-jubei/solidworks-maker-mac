#!/usr/bin/env python3
"""Exercise the Wine loader stub with a stand-in for Wine's loader; runs no Wine.

SOLIDWORKS runs from SolidWorks.app; every other program from a bundle of its own under
programs/, made on first use, so each Wine window has a bundle identifier; without
named-app.noindex the original loader runs."""
import os
import plistlib
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parent.parent

with TemporaryDirectory(prefix='sw-named-loader-') as temporary:
    unix = Path(temporary).resolve() / 'wine/lib/wine/x86_64-unix'
    unix.mkdir(parents=True)
    stub = unix / 'wine'
    subprocess.run(['/usr/bin/xcrun', 'clang', '-arch', 'x86_64', '-mmacosx-version-min=10.15', '-O2', '-Wall',
                    '-Werror', '-o', str(stub), str(root / 'scripts/tools/wine-loader-stub.c')], check=True)
    # The stand-in loader reports which copy of it ran, and with which arguments.
    (unix / 'wine.stock').write_text('#!/bin/sh\nprintf "%s|%s\\n" "$0" "$*"\n')
    (unix / 'wine.stock').chmod(0o755)
    (unix / 'ntdll.so').write_text('')

    def run(*args):
        result = subprocess.run([str(stub), *args], capture_output=True, text=True, check=True)
        ran, _, rest = result.stdout.strip().partition('|')
        return Path(ran), rest

    # Without the named-app folder (not installed), everything runs the original loader.
    ran, rest = run('C:\\Program Files\\Vendor\\Setup Tool.exe', '/x')
    assert ran == unix / 'wine.stock' and rest == 'C:\\Program Files\\Vendor\\Setup Tool.exe /x', (ran, rest)

    named = unix / 'named-app.noindex'
    named.mkdir()
    ran, rest = run('C:\\Program Files\\Vendor\\DSYInsAppliGUI.exe', '-CDpath', 'C:\\x')
    app = named / 'programs/dsyinsappligui.app'
    assert ran == app / 'Contents/MacOS/wine' and rest.endswith('-CDpath C:\\x'), ran
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    assert info['CFBundleIdentifier'] == 'local.solidworks-wine.program.dsyinsappligui', info
    assert info['CFBundleDisplayName'] == 'DSYInsAppliGUI' and info['CFBundleExecutable'] == 'wine'
    # No Dock icon until Wine shows a window (helpers stay out of the Dock).
    assert info['LSUIElement'] is True
    assert os.readlink(app / 'Contents/MacOS/ntdll.so') == '../../../../../ntdll.so'
    assert (app / 'Contents/MacOS/ntdll.so').resolve() == unix / 'ntdll.so'
    # Reused on the next start; no build folders are left behind.
    assert run('c:/x/DSYInsAppliGUI.exe')[0] == app / 'Contents/MacOS/wine'
    assert sorted(p.name for p in (named / 'programs').iterdir()) == ['dsyinsappligui.app']
    # Distinct programs get distinct bundles; odd characters stay out of the identifier.
    assert run('Z:\\apps\\Start TUI<1>.exe')[0] == named / 'programs/start-tui1.app/Contents/MacOS/wine'
    # Options are not programs.
    assert run('--version')[0] == unix / 'wine.stock'

    # SOLIDWORKS uses its own app when present, else the original loader.
    solidworks = named / 'SolidWorks.app/Contents/MacOS'
    assert run('C:\\SW\\SLDWORKS.exe')[0] == unix / 'wine.stock'
    solidworks.mkdir(parents=True)
    (solidworks / 'SolidWorks').write_text((unix / 'wine.stock').read_text())
    (solidworks / 'SolidWorks').chmod(0o755)
    (solidworks / 'ntdll.so').symlink_to('../../../../ntdll.so')
    assert run('C:\\SW\\SLDWORKS.exe')[0] == solidworks / 'SolidWorks'

    # A read-only folder: no bundle can be made, so the original loader runs.
    (named / 'programs').chmod(0o555)
    try:
        assert run('C:\\other.exe')[0] == unix / 'wine.stock'
    finally:
        (named / 'programs').chmod(0o755)

print('Passed: original loader without named apps, per-program bundles (identifier, name, ntdll link, reuse), SOLIDWORKS app, options and unwritable fallback.')
