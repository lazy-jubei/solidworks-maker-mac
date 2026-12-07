#!/usr/bin/env python3
"""Show SOLIDWORKS under its own name and icon in the Dock and Activity Monitor, and build its
macOS file panel (mac-file-panel.m), which keeps its own bundle beside it.

Usage: named-app.py install WINE_APP PREFIX | named-app.py restore WINE_APP

macOS names an unbundled program after its file, so every Wine program is "wine". Wine starts
programs through lib/wine/x86_64-unix/wine; a small stub there sends sldworks.exe to a copy of
Wine's loader inside SolidWorks.app, and everything else (the SOLIDWORKS installer, the
Launcher) to one inside Wine.app, so every Wine window belongs to a bundle with an identifier
that accessibility and automation tools can address. Without them it uses the original
(wine.stock). Stop Wine first. Paths inside the bundle are relative, so the image can mount elsewhere.
"""
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile

MARKER = b'solidworks-wine named loader'
MACH_O = (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe')
TOOLS = Path(__file__).resolve().parent
NAME = 'SolidWorks'
# Spotlight skips .noindex folders: only the launcher in Applications should be listed.
FOLDER = 'named-app.noindex'


def icon(prefix, destination):
    """Use the icon from the installed program. It is the vendor's, so it isn't shipped here."""
    program = next(prefix.glob('drive_c/Program Files/Dassault Systemes/*/SOLIDWORKS/sldworks.exe'), None)
    if program is None:
        return False
    with tempfile.TemporaryDirectory(prefix='sw-icon-') as work:
        result = subprocess.run([sys.executable, str(TOOLS / 'exe-icon.py'), str(program), f'{work}/icon'],
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        if result.returncode:
            return False
        png = f'{work}/square.png'
        # A 256-pixel image is one of the sizes sips accepts for an icon file.
        for command in (['sips', '-s', 'format', 'png', '-z', '256', '256', result.stdout.strip(), '--out', png],
                        ['sips', '-s', 'format', 'icns', png, '--out', str(destination)]):
            if subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
                return False
    return destination.is_file()


def build(app, unix, stock, prefix, identifier='local.solidworks-wine.app', name=NAME,
          display=NAME, executable=NAME):
    contents = app / 'Contents'
    (contents / 'MacOS').mkdir(parents=True)
    (contents / 'Resources').mkdir()
    shutil.copy2(stock, contents / 'MacOS' / executable)
    # Wine's loader opens the ntdll.so beside it, then finds the rest from where that really is.
    (contents / 'MacOS/ntdll.so').symlink_to('../../../../ntdll.so')
    info = {'CFBundleIdentifier': identifier, 'CFBundleName': name,
            'CFBundleDisplayName': display, 'CFBundleExecutable': executable, 'CFBundlePackageType': 'APPL',
            'CFBundleVersion': '1', 'NSPrincipalClass': 'WineApplication',
            'LSMinimumSystemVersion': '10.15'}
    # A bundle without an icon shows as a blank tile. Only SOLIDWORKS has one of its own.
    if prefix is not None and icon(prefix, contents / 'Resources/AppIcon.icns'):
        info['CFBundleIconFile'] = 'AppIcon.icns'
    with (contents / 'Info.plist').open('wb') as out:
        plistlib.dump(info, out)
    # A bundle changes where the Vulkan loader looks for its driver.
    if (unix / '../../libMoltenVK.dylib').is_file():
        icd = contents / 'Resources/vulkan/icd.d'
        icd.mkdir(parents=True)
        (icd / 'MoltenVK_icd.json').write_text(json.dumps({'file_format_version': '1.0.0', 'ICD': {
            'library_path': os.path.relpath(unix / '../../libMoltenVK.dylib', unix / FOLDER / f'{app.name}/Contents/Resources/vulkan/icd.d'),
            'api_version': '1.4.0', 'is_portability_driver': True}}) + '\n')
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(app)], check=True,
                   stderr=subprocess.DEVNULL)


def build_panel(app):
    """Wine's file dialog starts this to show the macOS open/save panel."""
    (app / 'Contents/MacOS').mkdir(parents=True)
    with (app / 'Contents/Info.plist').open('wb') as out:
        plistlib.dump({'CFBundleIdentifier': 'local.solidworks-wine.file-panel', 'CFBundleName': NAME,
                       'CFBundleExecutable': 'file-panel', 'CFBundlePackageType': 'APPL',
                       'CFBundleVersion': '1', 'LSUIElement': True, 'LSMinimumSystemVersion': '11.0'}, out)
    subprocess.run(['/usr/bin/xcrun', 'clang', '-fobjc-arc', '-Wall', '-O2', '-arch', 'x86_64', '-arch', 'arm64',
                    '-mmacosx-version-min=11.0', '-framework', 'AppKit', '-o',
                    str(app / 'Contents/MacOS/file-panel'), str(TOOLS / 'mac-file-panel.m')], check=True)
    subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(app)], check=True,
                   stderr=subprocess.DEVNULL)


def install(wine_app, prefix):
    unix = wine_app.resolve() / 'Contents/Resources/wine/lib/wine/x86_64-unix'
    loader, stock, app = unix / 'wine', unix / 'wine.stock', unix / FOLDER / f'{NAME}.app'
    if not loader.is_file() or not (unix / 'ntdll.so').is_file():
        sys.exit(f'Expected Wine in {unix}')
    current = loader.read_bytes()
    if MARKER not in current:
        if current[:4] not in MACH_O:
            sys.exit(f'Unrecognized Wine loader: {loader}')
        # Wine's own loader, possibly newer than the one saved earlier.
        shutil.copy2(loader, unix / 'wine.stock.new')
        (unix / 'wine.stock.new').replace(stock)
    elif not stock.is_file() or MARKER in stock.read_bytes():
        sys.exit(f'The original Wine loader is missing: {stock}')
    staging = Path(tempfile.mkdtemp(prefix='.named-app-', suffix='.noindex', dir=unix))
    try:
        built = staging / app.name
        build(built, unix, stock, prefix)
        panel = app.with_name('SolidWorks File Panel.app')
        build_panel(staging / panel.name)
        other = app.with_name('Wine.app')
        build(staging / other.name, unix, stock, None, 'local.solidworks-wine.wine', 'Wine',
              'SolidWorks Maker (Wine)', 'wine')
        stub = staging / 'wine'
        subprocess.run(['/usr/bin/xcrun', 'clang', '-arch', 'x86_64', '-mmacosx-version-min=10.15', '-O2', '-Wall',
                        '-o', str(stub), str(TOOLS / 'wine-loader-stub.c')], check=True)
        subprocess.run(['/usr/bin/codesign', '--force', '--sign', '-', str(stub)], check=True,
                       stderr=subprocess.DEVNULL)
        app.parent.mkdir(exist_ok=True)
        if app.exists():
            app.rename(staging / 'previous.app')
        built.rename(app)
        if panel.exists():
            panel.rename(staging / 'previous panel.app')
        (staging / panel.name).rename(panel)
        if other.exists():
            other.rename(staging / 'previous wine.app')
        (staging / other.name).rename(other)
        stub.replace(loader)
    finally:
        shutil.rmtree(staging)
    print(f'SolidWorks has its own name in the Dock: {app}')


def restore(wine_app):
    unix = wine_app.resolve() / 'Contents/Resources/wine/lib/wine/x86_64-unix'
    if MARKER not in (unix / 'wine').read_bytes():
        sys.exit('The Wine loader is already the original.')
    shutil.copy2(unix / 'wine.stock', unix / 'wine.new')
    (unix / 'wine.new').replace(unix / 'wine')
    shutil.rmtree(unix / FOLDER, ignore_errors=True)


if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] == 'install':
        install(Path(sys.argv[2]), Path(sys.argv[3]))
    elif len(sys.argv) == 3 and sys.argv[1] == 'restore':
        restore(Path(sys.argv[2]))
    else:
        sys.exit(__doc__)
