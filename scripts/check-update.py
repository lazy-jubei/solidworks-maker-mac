#!/usr/bin/env python3
"""Exercise data preservation, source rollback, and stopped-prefix runtime updates."""
import importlib.util
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import struct
import subprocess
import tarfile
from tempfile import TemporaryDirectory
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location('updater', ROOT / 'scripts/tools/update-project.py')
updater = importlib.util.module_from_spec(spec)
spec.loader.exec_module(updater)


def put(path, text='new', executable=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    if executable:
        path.chmod(0o755)


def refuse(source, target):
    try:
        updater.update(source, target)
    except (ValueError, OSError):
        return
    raise AssertionError('Unsafe update accepted')


with TemporaryDirectory(prefix='sw-update-check-') as tmp:
    base = Path(tmp).resolve()
    source, target = base / 'release', base / 'nested/install with spaces'
    for name in ['install.sh', 'setup.sh', 'scripts/env.sh', 'scripts/update.sh', 'scripts/new/nested.sh']:
        put(source / name, executable=True)
    put(target / 'scripts/env.sh', 'old env')
    put(target / 'scripts/obsolete.sh', 'old script')
    put(target / updater.MANIFEST, json.dumps(['scripts/env.sh', 'scripts/obsolete.sh']))
    # Include files inside and outside the Wine image, plus caches and user config.
    preserved = ['config.local.zsh', 'cache/package.tar.xz', 'tools/helper', 'logs/a.log',
                 'swwine.sparsebundle/bands/1', 'prefix-11.16/drive_c/models/part.SLDPRT',
                 'my-part.SLDPRT', 'scripts/local-custom.sh']
    for name in preserved:
        put(target / name, 'user content')
    updater.update(source, target)
    assert all((target / name).read_text() == 'user content' for name in preserved)
    assert not (target / 'scripts/obsolete.sh').exists()
    assert (target / 'scripts/new/nested.sh').stat().st_mode & 0o111
    backup = next((target / '.sw-update-backups').iterdir())
    assert (backup / 'scripts/env.sh').read_text() == 'old env'
    assert (backup / 'scripts/obsolete.sh').read_text() == 'old script'
    # A failed replacement restores files and manifest, including removed sources.
    before = {p.relative_to(target): p.read_bytes() for p in target.rglob('*')
              if p.is_file() and '.sw-update-backups' not in p.parts}
    put(source / 'scripts/env.sh', 'next env')
    real_replace = os.replace
    count = [0]
    def fail_replace(src, dst):
        count[0] += 1
        if count[0] == 3:
            raise OSError('injected write failure')
        return real_replace(src, dst)
    with patch.object(updater.os, 'replace', fail_replace):
        refuse(source, target)
    assert all((target / name).read_bytes() == data for name, data in before.items())
    # Refuse protected manifests, symlinks, and directory conflicts before writes.
    manifest = (target / updater.MANIFEST).read_bytes()
    for bad in ['../outside', 'config.local.zsh', 'swwine.sparsebundle/bands/1', '/absolute']:
        (target / updater.MANIFEST).write_text(json.dumps([bad]))
        refuse(source, target)
    (target / updater.MANIFEST).write_bytes(manifest)
    (source / 'scripts/link').symlink_to(source / 'install.sh')
    refuse(source, target)
    (source / 'scripts/link').unlink()
    linked = base / 'linked install'
    linked.symlink_to(target)
    refuse(source, linked)
    external = base / 'external'
    external.mkdir()
    (target / 'scripts/new/nested.sh').unlink()
    (target / 'scripts/new').rmdir()
    (target / 'scripts/new').symlink_to(external, target_is_directory=True)
    refuse(source, target)
    assert not list(external.iterdir())
    (target / 'scripts/new').unlink()
    (target / '.git').mkdir()
    refuse(source, target)
    refuse(source, base / 'missing/nested/install')

    # Run the real one-command entry point against a fake release download. It
    # must update an old extracted installation without opening the reinstall UI.
    download = base / 'download/solidworks-maker-mac-v0.4.0'
    shutil.copytree(source, download)
    shutil.copy2(ROOT / 'scripts/tools/update-project.py', download / 'scripts/update-project.tmp')
    (download / 'scripts/tools').mkdir()
    (download / 'scripts/update-project.tmp').rename(download / 'scripts/tools/update-project.py')
    put(download / 'scripts/09-mac-launcher.sh', '#!/bin/zsh\nprint refreshed >> "$BOOT_CALLS"\n', True)
    put(download / 'scripts/install-guided.sh', '#!/bin/zsh\nprint REINSTALL >> "$BOOT_CALLS"\nexit 77\n', True)
    put(download / 'scripts/manage-existing.sh', '#!/bin/zsh\nprint gui-choice >> "$BOOT_CALLS"\n', True)
    archive = base / 'release.tar.gz'
    with tarfile.open(archive, 'w:gz') as tar:
        tar.add(download, arcname=download.name)
    checksum = base / 'SHA256SUMS'
    checksum.write_text(hashlib.sha256(archive.read_bytes()).hexdigest() + '  solidworks-maker-mac.tar.gz\n')
    fakebin = base / 'fakebin'
    put(fakebin / 'uname', '#!/bin/zsh\nprint Darwin\n', True)
    put(fakebin / 'curl', '''#!/bin/zsh
while (( $# )); do
  if [[ "$1" == -o ]]; then
    if [[ "$2" == */SHA256SUMS ]]; then cp "$BOOT_SUMS" "$2"; else cp "$BOOT_ARCHIVE" "$2"; fi
    exit
  fi
  shift
done
exit 2
''', True)
    installed = base / 'old extracted/install'
    put(installed / 'scripts/env.sh', 'old env')
    put(installed / 'config.local.zsh', 'settings')
    put(installed / 'swwine.sparsebundle/bands/1', 'Wine and CAD')
    boot_calls = base / 'boot-calls'
    boot_env = dict(os.environ, PATH=str(fakebin)+os.pathsep+os.environ['PATH'],
                    SW_INSTALL_DIR=str(installed), BOOT_CALLS=str(boot_calls),
                    BOOT_ARCHIVE=str(archive), BOOT_SUMS=str(checksum))
    def bootstrap(*args):
        return subprocess.run(['zsh', str(ROOT / 'install.sh'), *args], env=boot_env, capture_output=True, text=True)
    result = bootstrap()
    assert result.returncode == 0 and boot_calls.read_text().splitlines() == ['gui-choice'], result.stderr
    assert (installed / 'scripts/env.sh').read_text() == 'old env'
    boot_calls.unlink()
    result = bootstrap('--update')
    assert result.returncode == 0, result.stderr
    assert boot_calls.read_text().splitlines() == ['refreshed']
    assert (installed / 'config.local.zsh').read_text() == 'settings'
    assert (installed / 'swwine.sparsebundle/bands/1').read_text() == 'Wine and CAD'
    assert not (installed / '.sw-update-lock').exists()
    checksum.write_text('0'*64+'  solidworks-maker-mac.tar.gz\n')
    failed = bootstrap('--update')
    assert failed.returncode != 0 and boot_calls.read_text().splitlines() == ['refreshed']
    assert not (installed / '.sw-update-lock').exists()
    # A stale/concurrent update lock must block the bootstrap before any replacement.
    (installed / '.sw-update-lock').mkdir()
    assert bootstrap('--update').returncode != 0
    (installed / '.sw-update-lock').rmdir()

    # The staged GUI manager runs from the downloaded release while targeting an
    # old installation. Exercise its real protocol, copy and cancellation paths.
    staged, managed = base / 'staged release', base / 'managed installation'
    for name in ['install.sh', 'setup.sh', 'scripts/update.sh']:
        put(staged / name, '# fixture\n')
    put(staged / 'scripts/env.sh', 'ROOT="$SW_PROJECT_ROOT"\n')
    for name in ['manage-existing.sh', 'tools/installer-ui.zsh', 'tools/update-project.py']:
        dest = staged / 'scripts' / name
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / 'scripts' / name, dest)
    put(staged / 'scripts/09-mac-launcher.sh', '#!/bin/zsh\nprint refreshed >> "$BOOT_CALLS"\n', True)
    put(staged / 'scripts/update-wine.sh', '#!/bin/zsh\nprint wine >> "$BOOT_CALLS"\n', True)
    put(staged / 'scripts/installation-complete.sh', '#!/bin/zsh\n[[ ! -e "$INCOMPLETE" ]]\n', True)
    put(staged / 'scripts/install-guided.sh', '#!/bin/zsh\nprint "reinstall:$SW_INSTALLER_REINSTALL" >> "$BOOT_CALLS"\n', True)
    put(managed / 'scripts/env.sh', '# old env\n')
    put(managed / 'keep.SLDPRT', 'CAD')
    manage_env = dict(os.environ, SW_INSTALLER_UI='app', BOOT_CALLS=str(boot_calls))
    def manager(answer):
        boot_calls.unlink(missing_ok=True)
        return subprocess.run(['zsh', str(staged / 'scripts/manage-existing.sh'), str(staged), str(managed)],
                              input=answer+'\n', env=manage_env, capture_output=True, text=True)
    result = manager('@@quit')
    assert result.returncode == 130 and not boot_calls.exists()
    assert (managed / 'scripts/env.sh').read_text() == '# old env\n'
    for choice, expected in [('update', ['refreshed','wine']), ('update-wine', ['refreshed','wine']),
                             ('reinstall', ['refreshed','reinstall:1'])]:
        result = manager(choice)
        assert result.returncode == 0, result.stderr
        assert boot_calls.read_text().splitlines() == expected
        assert (managed / 'keep.SLDPRT').read_text() == 'CAD'
        assert '@@sw\texisting' in result.stderr
        assert not (managed / '.sw-update-lock').exists()
    # Without a complete installation there is no Update/Reinstall question: it goes straight
    # to the Wine step, whose page finds the disk image or reinstalls.
    (base / 'incomplete').touch()
    manage_env['INCOMPLETE'] = str(base / 'incomplete')
    result = manager('')
    assert result.returncode == 0 and boot_calls.read_text().splitlines() == ['refreshed', 'wine'], result.stderr
    assert '@@sw\texisting' not in result.stderr
    del manage_env['INCOMPLETE']

    # Exercise the real runtime orchestration with fake mutation stages. A running
    # prefix refusal must precede all builds/deployments; no reset stage is supplied.
    project, volume = base / 'runtime project', base / 'Wine volume'
    scripts = project / 'scripts'
    shutil.copytree(ROOT / 'scripts/tools', scripts / 'tools', ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
    shutil.copy2(ROOT / 'scripts/update-wine.sh', scripts / 'update-wine.sh')
    prefix, app = volume / 'prefix', volume / 'Wine.app'
    image = project / 'swwine.sparsebundle'
    image.mkdir()
    put(prefix / 'system.reg', 'registry')
    put(prefix / 'drive_c/users/Public/Desktop/SOLIDWORKS Design.lnk')
    cad_exe = prefix / 'drive_c/Program Files/Dassault Systemes/SOLIDWORKS 3DEXPERIENCE R2027x/SOLIDWORKS/sldworks.exe'
    put(cad_exe)
    put(prefix / 'drive_c/models/keep.SLDPRT', 'CAD')
    calls = base / 'runtime-calls'
    modules = base / 'module-checks'
    env = dict(os.environ, UPDATE_TEST_CALLS=str(calls), UPDATE_TEST_MODULES=str(modules))
    local_runtime = base / 'local-wine'
    variables = {'ROOT': project, 'VOL': volume, 'IMAGE': image, 'WINEPREFIX': prefix, 'WINE_APP': app,
                 'SW_LEGACY_WINE_APP': app, 'SW_LOCAL_WINE_DIR': local_runtime,
                 'WINE_VERSION': '11.16', 'SW_CONFIG_FILE': project / 'config.local.zsh'}
    # The real release finder (it locates the installed SOLIDWORKS 3DEXPERIENCE R20xxx folder).
    real_env = (ROOT / 'scripts/env.sh').read_text()
    finder = real_env[real_env.index('sw_cad_release() {'):]
    finder = finder[:finder.index('\n}\n') + 3]
    put(scripts / 'env.sh', ''.join(f'export {k}={shlex.quote(str(v))}\n' for k, v in variables.items()) + finder)
    put(app / 'Contents/Resources/wine/bin/wine', '#!/bin/zsh\nexit 0\n', True)
    put(app / 'Contents/Resources/wine/bin/wineserver', '#!/bin/zsh\nprint -r -- "stop:$1" >> "$UPDATE_TEST_CALLS"\n', True)
    local_app = local_runtime / 'Wine Staging.app'
    put(local_app / 'Contents/Resources/wine/bin/wineserver',
        '#!/bin/zsh\nprint -r -- "stop:$1" >> "$UPDATE_TEST_CALLS"\n', True)
    stages = ['01-storage.sh', 'tools/check-setup-requirements.sh', '02-wine.sh',
              'build-shell32.sh', 'install-ntdll-shim.sh', 'build-mac-gdi.sh', 'build-button-capture.sh',
              'install-windows-fonts.sh', 'build-signin-tools.sh', 'install-dxmt.sh',
              '06-settings.sh', 'install-intel-renderer.sh', 'install-named-app.sh', '09-mac-launcher.sh']
    for name in stages:
        put(scripts / name, '#!/bin/zsh\nset -eu\n'
            f'print {shlex.quote(name)} >> "$UPDATE_TEST_CALLS"\n'
            f'[[ "${{UPDATE_TEST_FAIL:-}}" != {shlex.quote(name)} ]]\n', True)
    put(scripts / 'tools/require-stopped.py', 'import os,sys\nsys.exit(9 if os.environ.get("UPDATE_TEST_ACTIVE") else 0)\n')
    # The installed-module verification is part of the orchestration, but the fixture has no real
    # Wine to inspect, so it records that the check ran instead of running it.
    put(scripts / 'check-installed-modules.py',
        'import os\nopen(os.environ["UPDATE_TEST_MODULES"], "a").write("checked\\n")\n')
    def runtime(**extra):
        calls.unlink(missing_ok=True)
        modules.unlink(missing_ok=True)
        return subprocess.run(['zsh', str(scripts / 'update-wine.sh')], env=dict(env, **extra), capture_output=True, text=True)
    active = runtime(UPDATE_TEST_ACTIVE='1')
    assert active.returncode == 9 and calls.read_text().splitlines() == ['01-storage.sh']
    failed = runtime(UPDATE_TEST_FAIL='install-dxmt.sh')
    assert failed.returncode != 0 and calls.read_text().splitlines()[-2:] == ['stop:-k', 'stop:-w']
    assert '06-settings.sh' not in calls.read_text()
    assert not (local_runtime / '.ready').exists()
    assert not (project / '.sw-update-lock').exists()
    result = runtime()
    assert result.returncode == 0, result.stderr
    assert (local_runtime / '.ready').is_file()
    assert modules.read_text().splitlines() == ['checked']
    lines = calls.read_text().splitlines()
    assert [n for n in lines if not n.startswith('stop:')] == stages
    assert lines[lines.index('install-dxmt.sh')-2:lines.index('install-dxmt.sh')] == ['stop:-k', 'stop:-w']
    assert (prefix / 'drive_c/models/keep.SLDPRT').read_text() == 'CAD'
    assert not (project / '.sw-update-lock').exists()
    # A stale shortcut is insufficient evidence of a usable installation.
    cad_exe.unlink()
    mismatch = runtime()
    assert mismatch.returncode != 0 and calls.read_text().splitlines() == ['01-storage.sh']
    assert str(image) in mismatch.stderr and 'SW_IMAGE' in mismatch.stderr
    def recovery(answer):
        return subprocess.run(['zsh', str(scripts / 'update-wine.sh')],
                              env=dict(env, SW_INSTALLER_UI='app'), input=answer,
                              capture_output=True, text=True)
    cancelled = recovery('@@reinstall\n@@quit\n')
    assert cancelled.returncode == 130 and 'missing-installation' in cancelled.stderr
    assert 'Delete and Reinstall' in cancelled.stderr
    confirmed = recovery('@@reinstall\nok\n')
    assert confirmed.returncode == 20 and 'Delete and Reinstall' in confirmed.stderr
    assert (prefix / 'drive_c/models/keep.SLDPRT').read_text() == 'CAD'

    # A new install folder whose own image is missing adopts the complete installation on the
    # image already mounted at its mount point (the earlier install's), with the real env.sh,
    # storage step and mount tool, and a fake hdiutil. Ambiguous images are left alone.
    adopt = base / 'adopt'
    project = adopt / 'new install'
    shutil.copytree(ROOT / 'scripts/tools', project / 'scripts/tools', ignore=shutil.ignore_patterns('__pycache__', '*.pyc'))
    for name in ['env.sh', '01-storage.sh', 'update-wine.sh']:
        shutil.copy2(ROOT / 'scripts' / name, project / 'scripts' / name)
    put(project / 'scripts/tools/require-stopped.py', 'import sys\nsys.exit(9)\n')
    old_image, volume = adopt / 'old install/swwine.sparsebundle', adopt / 'SWWine'
    put(old_image / 'Info.plist', 'plist')
    arguments = '-tenant=TENANT1 -3DRegistryURL=https://eu1-makers-registry.3dexperience.3ds.com'
    link = (struct.pack('<I', 0x4c) + bytes.fromhex('0114020000000000c000000000000046')
            + struct.pack('<I', 32) + bytes(52) + struct.pack('<H', len(arguments)) + arguments.encode('cp1252'))
    def installation(name):
        prefix = volume / name
        put(prefix / 'system.reg', 'registry')
        (prefix / 'drive_c/users/Public/Desktop').mkdir(parents=True)
        (prefix / 'drive_c/users/Public/Desktop/SOLIDWORKS Design.lnk').write_bytes(link)
        put(prefix / 'drive_c/Program Files/Dassault Systemes/SOLIDWORKS 3DEXPERIENCE R2026x/SOLIDWORKS/sldworks.exe')
    installation('prefix-qa')
    put(volume / 'prefix-template-11.16/system.reg', 'registry')  # prepared, nothing installed
    config = project / 'config.local.zsh'
    placeholder = f"export SW_TENANT='YOUR_TENANT_ID'\nexport SW_VOL={shlex.quote(str(volume))}\n"
    fakebin = adopt / 'bin'
    put(fakebin / 'hdiutil', '#!/usr/bin/env python3\nimport plistlib,sys\n'
        f'assert sys.argv[1:] == ["info", "-plist"], sys.argv\n'
        f'sys.stdout.buffer.write(plistlib.dumps({{"images": [{{"image-path": {str(old_image)!r}, '
        f'"system-entities": [{{"mount-point": {str(volume)!r}}}]}}]}}))\n', True)
    adopt_env = dict(os.environ, SW_LOCAL_SUPPORT=str(adopt / 'support'), PATH=f'{fakebin}{os.pathsep}{os.environ["PATH"]}')
    for name in ['SW_IMAGE', 'SW_VOL', 'SW_PREFIX', 'SW_PROJECT_ROOT', 'SW_CONFIG_FILE', 'SW_INSTALLER_UI']:
        adopt_env.pop(name, None)
    def adopting():
        return subprocess.run(['zsh', str(project / 'scripts/update-wine.sh')], env=adopt_env, capture_output=True, text=True)
    config.write_text(placeholder)
    adopted = adopting()
    # 9: the fake require-stopped ends the run right after the storage decision.
    assert adopted.returncode == 9, adopted.stderr
    assert 'Using the SOLIDWORKS installation' in adopted.stdout, adopted.stdout
    def saved():
        return subprocess.run(['zsh', '-c', f'source {shlex.quote(str(config))}; print -r -- "$SW_IMAGE|$SW_VOL|${{SW_PREFIX-}}|$SW_TENANT"'],
                              env={'PATH': os.environ['PATH']}, capture_output=True, text=True, check=True).stdout.strip()
    assert saved() == f'{old_image}|{volume}|{volume}/prefix-qa|TENANT1', saved()
    assert not list(project.glob('.sw-image-config.*')) and not (project / '.sw-update-lock').exists()
    # Two installations and no standard one: nothing is guessed or changed.
    installation('prefix-other')
    config.write_text(placeholder)
    ambiguous = adopting()
    assert ambiguous.returncode == 1 and 'No complete SOLIDWORKS installation' in ambiguous.stderr, ambiguous.stderr
    assert config.read_text() == placeholder
    assert not list(project.glob('.sw-image-config.*')) and not (project / '.sw-update-lock').exists()
    # The standard prefix wins over other complete ones, and needs no SW_PREFIX.
    installation('prefix-11.16')
    adopted = adopting()
    assert adopted.returncode == 9, adopted.stderr
    assert saved() == f'{old_image}|{volume}||TENANT1', saved()

print('Passed: managed update preservation, rollback, obsolete cleanup, unsafe destinations, runtime ordering/failure and active-prefix refusal, adopting the mounted earlier installation.')
