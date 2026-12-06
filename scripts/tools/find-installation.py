#!/usr/bin/env python3
"""Find SolidWorks Maker installations on this Mac, for the installer's Uninstall option.

  find-installation.py [--exclude <folder>]   installations, as JSON
  find-installation.py --apps <folder>         the SolidWorks apps built from that folder
  find-installation.py --mounted <mount point> the disk image mounted there, if any

Prints one JSON object: {"found": [{"root", "how"}...], "traces": [...]}. "found" lists
installation folders, most likely first; "traces" lists things that show an installation
exists (the SolidWorks app, a mounted SolidWorks disk image) whose folder could not be
worked out, so the installer can ask the user where it is. Reads only; changes nothing.

Ways tried, in order:
  1. the default folder (SW_INSTALL_DIR, else ~/SolidWorksMakerMac)
  2. the folder the SolidWorks app in ~/Applications was built from (its launch script names
     the installation's config.local.zsh)
  3. the folder earlier releases and copies used, ~/Library/Application Support/SolidWorksWine
  4. the folder holding the disk image mounted at /Volumes/SWWine
"""
import json
import os
import plistlib
import shlex
import subprocess
import sys
from pathlib import Path

HOME = Path(os.environ.get('HOME', str(Path.home())))
APP_IDS = ('local.solidworks-wine.launcher', 'local.solidworks-wine.launcher.fresh')
APP_NAMES = ('SolidWorks.app', 'SolidWorks (Wine).app', 'SolidWorks Fresh.app', 'SolidWorks Fresh (Wine).app')


def is_installation(folder):
    """A folder the installer made: its scripts, not a symlink and not a development checkout."""
    folder = Path(folder)
    return (folder.is_dir() and not folder.is_symlink() and (folder / 'scripts/env.sh').is_file()
            and not (folder / '.git').exists())


def our_apps():
    for name in APP_NAMES:
        bundle = HOME / 'Applications' / name
        try:
            with (bundle / 'Contents/Info.plist').open('rb') as info:
                if not bundle.is_symlink() and plistlib.load(info).get('CFBundleIdentifier') in APP_IDS:
                    yield bundle
        except (OSError, ValueError, plistlib.InvalidFileException):
            continue


def app_config(bundle):
    """The config.local.zsh named by the app's launch script, or None."""
    try:
        lines = (bundle / 'Contents/Resources/launch.sh').read_text(errors='replace').splitlines()
    except OSError:
        return None
    for line in lines:
        if line.startswith('export SW_CONFIG_FILE='):
            try:
                words = shlex.split(line[len('export '):])
            except ValueError:
                return None
            if len(words) == 1:
                return Path(words[0].split('=', 1)[1])
    return None


def mounted_image(volume='/Volumes/SWWine'):
    try:
        info = plistlib.loads(subprocess.check_output(['hdiutil', 'info', '-plist'], stderr=subprocess.DEVNULL))
    except (OSError, subprocess.CalledProcessError, ValueError, plistlib.InvalidFileException):
        return None
    for image in info.get('images', []) or []:
        for entity in image.get('system-entities', []) or []:
            if entity.get('mount-point') and os.path.realpath(entity['mount-point']) == os.path.realpath(volume):
                return image.get('image-path')
    return None


def find(exclude=None):
    found, traces, seen = [], [], set()
    excluded = os.path.realpath(exclude) if exclude else None

    def add(folder, how):
        real = os.path.realpath(folder)
        if real in seen or real == excluded:
            return True
        if is_installation(folder):
            seen.add(real)
            found.append({'root': real, 'how': how})
            return True
        return False

    add(os.environ.get('SW_INSTALL_DIR') or HOME / 'SolidWorksMakerMac', 'default folder')
    for bundle in our_apps():
        config = app_config(bundle)
        if not (config and add(config.parent, f'the {bundle.stem} app in Applications')):
            if config is None or os.path.realpath(config.parent) != excluded:
                traces.append({'what': str(bundle), 'how': f'the {bundle.stem} app in Applications'})
    add(HOME / 'Library/Application Support/SolidWorksWine', 'the folder earlier releases used')
    image = mounted_image()
    if image and not add(Path(image).parent, 'the disk image mounted at /Volumes/SWWine'):
        if not any(os.path.realpath(image).startswith(entry['root'] + os.sep) for entry in found):
            traces.append({'what': image, 'how': 'the disk image mounted at /Volumes/SWWine'})
    return {'found': found, 'traces': traces}


def apps_of(root):
    """The SolidWorks apps in ~/Applications that were built from this installation."""
    real = os.path.realpath(root)
    return [str(bundle) for bundle in our_apps()
            if (config := app_config(bundle)) and os.path.realpath(config.parent) == real]


if __name__ == '__main__':
    args = sys.argv[1:]
    if len(args) == 2 and args[0] == '--apps':
        print('\n'.join(apps_of(args[1])))
    elif len(args) == 2 and args[0] == '--mounted':
        print(mounted_image(args[1]) or '')
    elif args == [] or (len(args) == 2 and args[0] == '--exclude'):
        print(json.dumps(find(args[1] if args else None)))
    else:
        raise SystemExit('Usage: find-installation.py [--exclude <folder>] | --apps <folder> | --mounted <mount point>')
