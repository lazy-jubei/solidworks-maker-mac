#!/usr/bin/env python3
"""Exercise installation detection and Uninstall in a fake home folder, with fake hdiutil and
trash commands: never mounts, ejects or moves anything real."""
import json
import os
from pathlib import Path
import plistlib
import shlex
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parent.parent


def put(path, text='x', executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    if executable:
        path.chmod(0o755)


def installation(folder, config=''):
    """A folder like the one install.sh makes: the real scripts, plus a config."""
    shutil.copytree(root / 'scripts', folder / 'scripts', ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
    put(folder / 'install.sh', '# fixture\n')
    put(folder / 'config.local.zsh', config)
    return folder


def app(home, name, config, identifier='local.solidworks-wine.launcher'):
    bundle = home / 'Applications' / name
    (bundle / 'Contents/Resources').mkdir(parents=True)
    (bundle / 'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier': identifier}))
    put(bundle / 'Contents/Resources/launch.sh', f'#!/bin/zsh\nexport SW_CONFIG_FILE={shlex.quote(str(config))}\n')
    return bundle


with TemporaryDirectory(prefix='sw-uninstall-check-') as temporary:
    base = Path(temporary).resolve()
    home, fakebin, trash = base / 'home with spaces', base / 'bin', base / 'Trash'
    support = home / 'Library/Application Support/SolidWorksWine'
    state, calls = base / 'hdiutil.json', base / 'calls'
    trash.mkdir()
    put(fakebin / 'hdiutil', '''#!/usr/bin/env python3
import json, os, plistlib, sys
args = sys.argv[1:]; state = os.environ['UNINSTALL_TEST_STATE']
open(os.environ['UNINSTALL_TEST_CALLS'], 'a').write(json.dumps(['hdiutil'] + args) + '\\n')
if args[:1] == ['info']:
    sys.stdout.buffer.write(plistlib.dumps(json.load(open(state))))
elif args[:1] == ['detach']:
    if os.environ.get('UNINSTALL_TEST_BUSY'): sys.exit('hdiutil: couldn\\'t eject - Resource busy')
    json.dump({'images': []}, open(state, 'w'))
else:
    sys.exit('unexpected hdiutil call')
''', True)
    put(fakebin / 'trash', '''#!/usr/bin/env python3
import json, os, shutil, sys
from pathlib import Path
# Like macOS's trash: every argument is a file to move ("--" included), and a missing one fails.
if len(sys.argv) != 2 or not os.path.lexists(sys.argv[1]): sys.exit(f'trash: cannot move {sys.argv[1:]}')
item = Path(sys.argv[-1]); target = Path(os.environ['UNINSTALL_TEST_TRASH']) / item.name
n = 1
while target.exists(): target = target.with_name(f'{item.name} {n}'); n += 1
open(os.environ['UNINSTALL_TEST_CALLS'], 'a').write(json.dumps(['trash', str(item)]) + '\\n')
shutil.move(str(item), str(target))
''', True)
    env = dict(os.environ, HOME=str(home), PATH=f'{fakebin}{os.pathsep}{os.environ["PATH"]}',
               UNINSTALL_TEST_STATE=str(state), UNINSTALL_TEST_CALLS=str(calls),
               UNINSTALL_TEST_TRASH=str(trash), SW_TRASH_COMMAND=str(fakebin / 'trash'))
    for name in ('SW_INSTALL_DIR', 'SW_IMAGE', 'SW_VOL', 'SW_PREFIX', 'SW_PROJECT_ROOT', 'SW_CONFIG_FILE',
                 'SW_LOCAL_SUPPORT', 'SW_TOOLS', 'SW_BUILD'):
        env.pop(name, None)

    def mounted(image=None, volume=None):
        state.write_text(json.dumps({'images': [] if image is None else
                                     [{'image-path': str(image), 'system-entities': [{'mount-point': str(volume)}]}]}))

    def find(*args):
        out = subprocess.run(['python3', str(root / 'scripts/tools/find-installation.py'), *args],
                             env=env, capture_output=True, text=True, check=True).stdout
        return json.loads(out)

    def uninstall(*args, **extra):
        calls.unlink(missing_ok=True)
        return subprocess.run(['zsh', str(root / 'scripts/uninstall.sh'), *args],
                              env=dict(env, **extra), capture_output=True, text=True)

    # Nothing installed: nothing found, so the Welcome page offers no Uninstall.
    mounted()
    assert find() == {'found': [], 'traces': []}

    # 1. The default folder.
    default = installation(home / 'SolidWorksMakerMac')
    assert [e['how'] for e in find()['found']] == ['default folder']
    # A development checkout or a symlink is never treated as an installation.
    (default / '.git').mkdir()
    assert find()['found'] == []
    (default / '.git').rmdir()

    # 2. An installation elsewhere, found through the SolidWorks app it built.
    moved = installation(base / 'Moved Install')
    bundle = app(home, 'SolidWorks.app', moved / 'config.local.zsh')
    found = find()['found']
    assert [e['root'] for e in found] == [str(default), str(moved)] and 'SolidWorks app' in found[1]['how']
    # --exclude leaves out the folder a new install is going into.
    assert [e['root'] for e in find('--exclude', str(default))['found']] == [str(moved)]

    # An app whose folder is gone is reported as a trace, so the installer asks where it is.
    shutil.rmtree(moved)
    result = find('--exclude', str(default))
    assert result['found'] == [] and [t['what'] for t in result['traces']] == [str(bundle)]
    shutil.rmtree(bundle)

    # 3. The folder earlier releases used, which is also every installation's shared support folder.
    legacy = installation(support, 'export SW_IMAGE="$HOME/Library/Application Support/SolidWorksWine/swwine.sparsebundle"\n')
    for shared in ('runtime.noindex/abc', 'toolchains.noindex/x', 'tools.noindex/other'):
        (support / shared).mkdir(parents=True)
    (support / 'swwine.sparsebundle').mkdir()
    assert [e['how'] for e in find('--exclude', str(default))['found']] == ['the folder earlier releases used']

    # 4. The folder holding the disk image mounted at /Volumes/SWWine.
    imaged = installation(base / 'Image Folder')
    (imaged / 'swwine.sparsebundle').mkdir()
    mounted(imaged / 'swwine.sparsebundle', '/Volumes/SWWine')
    hows = [e['how'] for e in find('--exclude', str(default))['found']]
    assert hows == ['the folder earlier releases used', 'the disk image mounted at /Volumes/SWWine'], hows
    # A mounted image in an unknown folder is a trace.
    mounted(base / 'elsewhere/swwine.sparsebundle', '/Volumes/SWWine')
    assert [t['what'] for t in find('--exclude', str(default))['traces']] == [str(base / 'elsewhere/swwine.sparsebundle')]
    mounted()

    # Uninstall --list: its app, an image kept outside the folder, the folder and its tools.
    volume = base / 'SWWine volume'
    outside_image = base / 'Images/swwine.sparsebundle'
    outside_image.mkdir(parents=True)
    (default / 'config.local.zsh').write_text(
        f'export SW_IMAGE={shlex.quote(str(outside_image))}\nexport SW_VOL={shlex.quote(str(volume))}\n')
    bundle = app(home, 'SolidWorks.app', default / 'config.local.zsh')
    other_app = app(home, 'SolidWorks Fresh.app', base / 'Someone Else/config.local.zsh', 'local.solidworks-wine.launcher.fresh')
    tools_key = subprocess.run(['zsh', '-c', f'unset SW_TOOLS; SW_PROJECT_ROOT={shlex.quote(str(default))}; source {shlex.quote(str(default / "scripts/env.sh"))}; print -r -- $SW_TOOLS'],
                               env=env, capture_output=True, text=True, check=True).stdout.strip()
    Path(tools_key).mkdir(parents=True)
    listed = uninstall('--list', str(default))
    assert listed.returncode == 0, listed.stderr
    assert listed.stdout.splitlines() == [str(bundle), str(outside_image), str(default), tools_key], listed.stdout
    assert not calls.exists() and default.exists()

    # The shared support folder as an installation: its own files go, *.noindex stays.
    listed = uninstall('--list', str(support)).stdout.splitlines()
    assert str(support / 'swwine.sparsebundle') in listed and str(support / 'scripts') in listed
    assert not any(item.endswith('.noindex') or '.noindex/' in item for item in listed), listed
    assert str(support) not in listed

    # Not an installation: refused, nothing moved.
    refused = uninstall(str(base / 'Images'))
    assert refused.returncode != 0 and 'Not a SolidWorks Maker installation' in refused.stderr and not calls.exists()

    # Image in use: the eject is never forced, so nothing is moved.
    mounted(outside_image, volume)
    busy = uninstall(str(default), UNINSTALL_TEST_BUSY='1')
    assert busy.returncode != 0 and 'in use' in busy.stderr, busy.stderr
    ops = [json.loads(line) for line in calls.read_text().splitlines()]
    assert ['hdiutil', 'detach', str(volume)] in ops and not any(op[0] == 'trash' for op in ops)
    assert not any('-force' in op for op in ops)
    assert default.exists() and bundle.exists() and outside_image.exists()

    # Success: ejected, then each item moved to the Trash; other installations' apps stay.
    done = uninstall(str(default))
    assert done.returncode == 0, done.stderr
    ops = [json.loads(line) for line in calls.read_text().splitlines()]
    assert [op[1] for op in ops if op[0] == 'trash'] == [str(bundle), str(outside_image), str(default), tools_key]
    assert not default.exists() and not bundle.exists() and not outside_image.exists() and not Path(tools_key).exists()
    assert other_app.exists() and (support / 'runtime.noindex/abc').is_dir()
    assert sorted(p.name for p in trash.iterdir()) == sorted([bundle.name, outside_image.name, default.name, Path(tools_key).name])

    # Uninstalling the installation in the shared folder keeps what other installations use.
    done = uninstall(str(support))
    assert done.returncode == 0, done.stderr
    assert sorted(p.name for p in support.iterdir()) == ['runtime.noindex', 'toolchains.noindex', 'tools.noindex']

    # A failed move (a network share has no Trash) is reported, not ignored.
    again = installation(home / 'SolidWorksMakerMac')
    put(fakebin / 'trash', '#!/bin/sh\nexit 1\n', True)
    failed = uninstall(str(again))
    assert failed.returncode != 0 and 'could not be moved to the Trash' in failed.stderr and again.exists()

    # The Welcome page, driven through the window's protocol (app mode): it offers Uninstall for
    # the earlier installation, lists what moves to the Trash, uninstalls it, then offers Start.
    put(fakebin / 'trash', 'import shutil,sys,os\n', False)
    (fakebin / 'trash').write_text('#!/usr/bin/env python3\nimport os, shutil, sys\nfrom pathlib import Path\n'
                                   'item = Path(sys.argv[-1])\nshutil.move(str(item), os.environ["UNINSTALL_TEST_TRASH"] + "/w-" + item.name)\n')
    (fakebin / 'trash').chmod(0o755)
    shutil.rmtree(other_app)  # its folder never existed; covered as a trace above
    earlier = installation(base / 'Earlier Install')
    app(home, 'SolidWorks.app', earlier / 'config.local.zsh')
    new_root = again  # left in place by the failed move above
    mounted()
    driver = f"""
export SW_INSTALLER_UI=app ROOT={shlex.quote(str(new_root))}
source {shlex.quote(str(root / 'scripts/tools/installer-ui.zsh'))}
installer_welcome 'Welcome text'
print -u2 WELCOME-DONE
"""
    answers = f'@@uninstall {earlier}\nok\nok\n'
    run = subprocess.run(['zsh', '-c', driver], env=env, input=answers, capture_output=True, text=True)
    messages = [line.split('\t') for line in run.stderr.splitlines() if line.startswith('@@sw\t')]
    pages = [m for m in messages if m[1] == 'message']
    assert run.returncode == 0 and 'WELCOME-DONE' in run.stderr, run.stderr
    # First page: Start, with the earlier installation as the Uninstall target.
    assert pages[0][2] == 'Start' and pages[0][6] == str(earlier) and 'SolidWorks app' in pages[0][4], pages[0]
    # Then the confirmation listing what goes to the Trash.
    assert pages[1][2] == 'Move to Trash' and str(earlier) in pages[1][4].replace('\\n', '\n'), pages[1]
    # Back on the first page: nothing left to uninstall, so no Uninstall button, and a note.
    assert pages[2][2] == 'Start' and (len(pages[2]) < 7 or pages[2][6] == '') and 'moved to the Trash' in pages[2][4], pages[2]
    assert not earlier.exists() and (trash / f'w-{earlier.name}').is_dir()
    # Quit on the confirmation leaves everything in place.
    keep = installation(base / 'Keep Install')
    app(home, 'SolidWorks Fresh.app', keep / 'config.local.zsh', 'local.solidworks-wine.launcher.fresh')
    run = subprocess.run(['zsh', '-c', driver], env=env, input=f'@@uninstall {keep}\n@@quit\n', capture_output=True, text=True)
    assert run.returncode == 130 and keep.exists(), run.stderr

print('Passed: detection by default folder, app, earlier-release folder and mounted image; traces; checkout refusal; '
      'uninstall list, Trash moves, shared-folder safety, busy-image refusal, failed moves and the Welcome page flow.')
