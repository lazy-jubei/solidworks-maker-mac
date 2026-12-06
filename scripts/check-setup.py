#!/usr/bin/env python3
"""Check setup ordering/failure guards with fake stages; never install or run Wine."""
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parent.parent


def executable(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text('#!/bin/zsh\nset -eu\n' + text)
    path.chmod(0o755)


def fixture(base):
    project = base / 'checkout with spaces'
    scripts = project / 'scripts'
    scripts.mkdir(parents=True)
    shutil.copy2(root / 'setup.sh', project / 'setup.sh')
    shutil.copy2(root / 'config.example.zsh', project / 'config.example.zsh')
    shutil.copy2(root / 'scripts/install-windows-fonts.sh', scripts / 'install-local-fonts.sh')
    executable(scripts / 'install-windows-fonts.sh',
               'if (( $# )); then exec "${0:A:h}/install-local-fonts.sh" "$@"; fi\n'
               'print auto-fonts >> "$SW_SETUP_TEST_CALLS"\n'
               'exit "${SW_SETUP_TEST_FAIL_FONTS:-0}"\n')
    volume = base / 'wine volume'
    prefix = volume / 'prefix'
    app = volume / 'Wine Staging.app'
    calls = base / 'calls'
    env = dict(os.environ, SW_SETUP_TEST_CALLS=str(calls))
    env.pop('SW_WINDOWS_FONTS_DIR', None)
    env['SW_SETUP_TEST_SERVER'] = str(app / 'Contents/Resources/wine/bin/wineserver')
    bin_dir = base / 'bin'
    env['PATH'] = str(bin_dir) + os.pathsep + env['PATH']
    executable(bin_dir / 'ps', 'if [[ "${SW_SETUP_TEST_ACTIVE:-0}" == 1 ]]; then print -r -- "$SW_SETUP_TEST_SERVER"; fi\n')
    executable(bin_dir / 'wineserver', 'print -r -- "stop:$1" >> "$SW_SETUP_TEST_CALLS"\n')
    executable(bin_dir / 'wine', 'print -r -- "wine:$1" >> "$SW_SETUP_TEST_CALLS"\n')
    (scripts / 'env.sh').write_text('\n'.join(f'{key}={shlex.quote(str(value))}' for key, value in {
        'ROOT': project, 'WINEPREFIX': prefix, 'WINE_APP': app,
        'SW_LEGACY_WINE_APP': app, 'SW_LOCAL_WINE_DIR': base / 'local-wine',
        'SW_BUILD_DIR': base / 'local-build',
        'SW_CONFIG_FILE': project / 'config.local.zsh', 'VOL': volume,
        'W_CACHE': base / 'cache', 'XDG_CACHE_HOME': base / 'xdg',
        'WINE_VERSION': '11.16', 'WINE_FLAVOR': 'staging', 'WINETRICKS_VERSION': '20260125',
    }.items()) + '\nexport WINEPREFIX\n')
    tools = scripts / 'tools'
    tools.mkdir()
    shutil.copy2(root / 'scripts/tools/require-stopped.py', tools / 'require-stopped.py')
    executable(tools / 'check-setup-requirements.sh', 'print prerequisites >> "$SW_SETUP_TEST_CALLS"\n')
    names = ['01-storage.sh', '02-wine.sh', '03-prefix.sh', 'build-shell32.sh',
             'install-ntdll-shim.sh', 'build-mac-gdi.sh', 'build-button-capture.sh']
    for name in names:
        # The compile-only build runs in the background, so its record says so.
        executable(scripts / name, f'print -r -- {shlex.quote(name)}"${{SW_BUILD_ONLY:+ compile}}" >> "$SW_SETUP_TEST_CALLS"\n'
                   f'if [[ "${{SW_SETUP_TEST_FAIL_STAGE:-}}" == {shlex.quote(name)} ]]; then exit 37; fi\n')
    with (scripts / '02-wine.sh').open('a') as script:
        script.write('[[ "$SW_PREPARE_LOCAL_WINE" == 1 ]]\nmkdir -p ' + shlex.quote(str(base / 'local-wine')) + '\n')
    # Preparing the prefix creates it.
    with (scripts / '03-prefix.sh').open('a') as script:
        script.write('mkdir -p "$WINEPREFIX/drive_c/windows/Fonts"; touch "$WINEPREFIX/system.reg"\n')
    return project, prefix, calls, env, names


with TemporaryDirectory(prefix='sw-setup-check-') as directory:
    base = Path(directory)
    project, prefix, calls, env, names = fixture(base)

    def run(*args):
        return subprocess.run([str(project / 'setup.sh'), *args], cwd=base,
                              env=env, capture_output=True, text=True)

    dry = run('--dry-run')
    assert dry.returncode == 0 and not calls.exists()
    assert not prefix.exists() and not (project / 'config.local.zsh').exists()
    env['SW_SETUP_TEST_ACTIVE'] = '1'
    active = run()
    assert active.returncode != 0 and 'stop this Wine prefix' in active.stderr
    assert not calls.exists() and not (project / 'config.local.zsh').exists()
    env.pop('SW_SETUP_TEST_ACTIVE')
    launcher = prefix / 'drive_c/Program Files/Dassault Systemes/3DEXPERIENCE Launcher/3DEXPERIENCELauncher.exe'
    launcher.parent.mkdir(parents=True)
    launcher.touch()
    installed = run()
    assert installed.returncode != 0 and 'already has the Launcher' in installed.stderr
    assert not calls.exists()
    launcher.unlink()
    def recorded():
        # The background compile may land anywhere before build-shell32 installs it.
        lines = calls.read_text().splitlines()
        if 'build-shell32.sh compile' in lines:
            assert 'build-shell32.sh' not in lines or lines.index('build-shell32.sh compile') < lines.index('build-shell32.sh'), lines
        return [line for line in lines if line != 'build-shell32.sh compile'], 'build-shell32.sh compile' in lines
    success = run()
    assert success.returncode == 0, success.stderr
    expected = ['prerequisites', *names[:3], 'stop:-k', 'stop:-w', *names[3:], 'auto-fonts', 'stop:-k', 'stop:-w']
    assert recorded() == (expected, True)
    # The prepared prefix is kept, with a stamp of the scripts that made it.
    template = prefix.parent / 'prefix-template-11.16'
    assert (template / '.sw-template-stamp').exists() and (template / 'drive_c').is_dir()
    # A new install copies it instead of preparing a prefix again.
    calls.unlink()
    shutil.rmtree(prefix)
    copied = run()
    assert copied.returncode == 0 and 'Copying the prepared Wine prefix' in copied.stdout, copied.stderr
    assert calls.read_text().splitlines() == ['prerequisites', *names[:2], 'auto-fonts', 'stop:-k', 'stop:-w']
    assert (prefix / 'drive_c').is_dir() and not (prefix / '.sw-template-stamp').exists()
    # Supplied fonts install when reusing a prepared prefix and stay out of the template.
    calls.unlink()
    shutil.rmtree(prefix)
    font_source = base / 'source fonts'
    font_source.mkdir()
    (font_source / 'SegoeUI.TTF').write_bytes(b'regular')
    (font_source / 'Tahoma.ttf').write_bytes(b'tahoma')
    env['SW_WINDOWS_FONTS_DIR'] = str(font_source)
    fonts_installed = run()
    assert fonts_installed.returncode == 0, fonts_installed.stderr
    assert 'Copying the prepared Wine prefix' in fonts_installed.stdout
    assert calls.read_text().splitlines() == [
        'prerequisites', *names[:2], 'wine:reg', 'wine:reg', 'stop:-k', 'stop:-w'
    ]
    fonts_rel = Path('drive_c/windows/Fonts')
    assert (prefix / fonts_rel / 'segoeui.ttf').read_bytes() == b'regular'
    assert (prefix / fonts_rel / 'tahoma.ttf').read_bytes() == b'tahoma'
    assert not list((template / fonts_rel).iterdir())
    env.pop('SW_WINDOWS_FONTS_DIR')
    # Automatic font download/install failures must fail setup, including template reuse.
    calls.unlink()
    shutil.rmtree(prefix)
    env['SW_SETUP_TEST_FAIL_FONTS'] = '38'
    font_failure = run()
    assert font_failure.returncode == 38, font_failure.stderr
    assert calls.read_text().splitlines()[-3:] == ['auto-fonts', 'stop:-k', 'stop:-w']
    env.pop('SW_SETUP_TEST_FAIL_FONTS')
    # A changed setup script makes the kept prefix stale: prepare from scratch again.
    calls.unlink()
    shutil.rmtree(prefix)
    with (project / 'scripts/03-prefix.sh').open('a') as script:
        script.write('# changed\n')
    stale = run()
    assert stale.returncode == 0 and 'Copying' not in stale.stdout
    assert recorded()[0] == expected
    assert (project / 'config.local.zsh').read_bytes() == (project / 'config.example.zsh').read_bytes()
    calls.unlink()
    custom = 'export SW_TENANT=keep-this-setting\n'
    (project / 'config.local.zsh').write_text(custom)
    env['SW_SETUP_TEST_FAIL_STAGE'] = '03-prefix.sh'
    failed = run()
    assert failed.returncode == 37, (failed.returncode, failed.stdout, failed.stderr)
    assert recorded()[0] == ['prerequisites', *names[:3]]
    assert (project / 'config.local.zsh').read_text() == custom

    # Run the actual dependency script against fake winetricks, wine and wineserver. .NET 4.8
    # comes from Microsoft's installers (pinned by checksum, already in the cache here).
    calls.unlink()
    shutil.copy2(root / 'scripts/03-prefix.sh', project / 'scripts/03-prefix.sh')
    (project / 'logs').mkdir(exist_ok=True)
    archive = base / 'cache/dotnet48/ndp48-x86-x64-allos-enu.exe'
    archive.parent.mkdir(parents=True)
    archive.write_bytes(b'test .NET installer')
    loader_archive = base / 'cache/dotnet40/dotNetFx40_Full_x86_x64.exe'
    loader_archive.parent.mkdir(parents=True)
    loader_archive.write_bytes(b'test .NET 4.0 package')
    script = project / 'scripts/03-prefix.sh'
    script.write_text(script.read_text().replace(
        '95889d6de3f2070c07790ad6cf2000d33d9a1bdfc6a381725ab82ab1c314fd53',
        hashlib.sha256(archive.read_bytes()).hexdigest()).replace(
        '65e064258f2e418816b304f646ff9e87af101e4c9552ab064bb74d281c38659f',
        hashlib.sha256(loader_archive.read_bytes()).hexdigest()))
    for folder in ('system32', 'syswow64'):
        (prefix / 'drive_c/windows' / folder).mkdir(parents=True, exist_ok=True)
    executable(base / 'bin/curl', 'print -r -- "curl:$*" >> "$SW_SETUP_TEST_CALLS"; exit 22\n')
    executable(base / 'bin/cabextract',
               'while [[ "$1" != -d ]]; do shift; done; mkdir -p "$2"\n'
               'print -r -- "cabextract:${@[-1]:t}" >> "$SW_SETUP_TEST_CALLS"\n'
               'print amd64 > "$2/_003_mscoree_dll_amd64"; print x86 > "$2/_003_mscoree_dll_x86"\n')
    executable(base / 'bin/winetricks', 'print -r -- "verb:$3" >> "$SW_SETUP_TEST_CALLS"\n'
               'if [[ "$3" == "${SW_SETUP_TEST_FAIL_VERB:-}" ]]; then exit 37; fi\n')
    executable(base / 'bin/wine',
               'print -r -- "wine:$1" >> "$SW_SETUP_TEST_CALLS"\n'
               'if [[ "$1" == */ndp48-x86-x64-allos-enu.exe && -z "${SW_DOTNET_BROKEN:-}" ]]; then\n'
               '  files="$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319"\n'
               '  mkdir -p "$files"; touch "$files/ngen.exe"\n'
               'elif [[ "$1" == */dotNetFx40_Full_x86_x64.exe ]]; then\n'
               '  touch "$WINEPREFIX/drive_c/${2#/x:C:\\\\}/netfx_Core.mzz"\n'
               'elif [[ "$1 $2" == "reg query" ]]; then print "    Release    REG_DWORD    0x80eb1"\n'
               'elif [[ "$1" == *csc.exe && -z "${SW_CSC_BROKEN:-}" ]]; then\n'
               '  touch "$WINEPREFIX/drive_c/dotnet-probe/p.exe"\n'
               'elif [[ "$1 ${2:-} ${5:-}" == "reg add InstallRoot" ]]; then print -r -- "installroot:$3=$9" >> "$SW_SETUP_TEST_CALLS"; fi\n')
    env['SW_SETUP_TEST_FAIL_VERB'] = 'none'
    dependency = subprocess.run(['zsh', str(script)], env=env, capture_output=True, text=True)
    assert dependency.returncode == 0, dependency.stderr
    lines = calls.read_text().splitlines()
    # The prefix is created once, fonts run beside the installers, and win11 comes last.
    assert lines[:2] == ['wine:wineboot', 'stop:-w'], lines
    verbs = [line for line in lines if line.startswith('verb:')]
    installers = [verb for verb in verbs if verb != 'verb:corefonts']
    assert sorted(verbs) == sorted(['verb:corefonts', 'verb:vcrun2022', 'verb:remove_mono', 'verb:msxml6', 'verb:win11'])
    assert installers == ['verb:vcrun2022', 'verb:remove_mono', 'verb:msxml6', 'verb:win11'], lines
    # Cached installers that match their checksums are not downloaded again.
    assert not any(line.startswith('curl:') for line in lines), lines
    assert lines.index(f'wine:{archive}') < lines.index('verb:msxml6'), lines
    # Microsoft's CLR loader replaces Wine's in both system folders, and the unpacked package is removed.
    assert 'cabextract:netfx_Core.mzz' in lines, lines
    assert (prefix / 'drive_c/windows/system32/mscoree.dll').read_text().strip() == 'amd64'
    assert (prefix / 'drive_c/windows/syswow64/mscoree.dll').read_text().strip() == 'x86'
    assert not list((prefix / 'drive_c').glob('dotnet40-unpack.*'))
    # Both registry views name their framework folder; csc can't find its references without it.
    assert 'installroot:HKLM\\Software\\Microsoft\\.NETFramework=C:\\windows\\Microsoft.NET\\Framework64\\' in lines, lines
    assert 'installroot:HKLM\\Software\\Wow6432Node\\Microsoft\\.NETFramework=C:\\windows\\Microsoft.NET\\Framework\\' in lines, lines
    assert lines.index('cabextract:netfx_Core.mzz') > max(i for i, line in enumerate(lines) if line.startswith('installroot:')), lines
    # A failing installer stops the run before the rest.
    calls.unlink()
    env['SW_SETUP_TEST_FAIL_VERB'] = 'vcrun2022'
    dependency = subprocess.run(['zsh', str(script)], env=env, capture_output=True, text=True)
    assert dependency.returncode == 37, dependency.stderr
    lines = calls.read_text().splitlines()
    assert 'verb:vcrun2022' in lines and f'wine:{archive}' not in lines and 'verb:win11' not in lines, lines
    assert 'Dependency vcrun2022 failed' in dependency.stderr
    # A failing font install fails the run too, after the installers.
    calls.unlink()
    env['SW_SETUP_TEST_FAIL_VERB'] = 'corefonts'
    dependency = subprocess.run(['zsh', str(script)], env=env, capture_output=True, text=True)
    assert dependency.returncode == 37 and 'verb:win11' not in calls.read_text(), dependency.stderr
    env['SW_SETUP_TEST_FAIL_VERB'] = 'none'
    # A .NET install that registers no runtime stops before the loader and the later steps.
    calls.unlink()
    shutil.rmtree(prefix / 'drive_c/windows/Microsoft.NET')
    broken = subprocess.run(['zsh', str(script)], env=dict(env, SW_DOTNET_BROKEN='1'), capture_output=True, text=True)
    assert broken.returncode != 0 and 'did not register a complete runtime' in broken.stderr, broken.stderr
    assert 'cabextract:netfx_Core.mzz' not in calls.read_text() and 'verb:win11' not in calls.read_text()
    # A compiler that can't build a program stops the run with a clear message.
    calls.unlink()
    compile_broken = subprocess.run(['zsh', str(script)], env=dict(env, SW_CSC_BROKEN='1'), capture_output=True, text=True)
    assert compile_broken.returncode != 0 and 'cannot build a test program' in compile_broken.stderr, compile_broken.stderr
    assert 'verb:msxml6' not in calls.read_text() and not (prefix / 'drive_c/dotnet-probe').exists()
    # A cached installer with the wrong contents is downloaded again (here the download fails).
    calls.unlink()
    archive.write_bytes(b'damaged')
    redownload = subprocess.run(['zsh', str(script)], env=env, capture_output=True, text=True)
    assert redownload.returncode != 0 and any(line.startswith('curl:') for line in calls.read_text().splitlines())

# Also refuse an existing Launcher first discovered after its image is attached.
with TemporaryDirectory(prefix='sw-mounted-setup-check-') as directory:
    base = Path(directory)
    project, prefix, calls, env, names = fixture(base)
    launcher = prefix / 'drive_c/Program Files/Dassault Systemes/3DEXPERIENCE Launcher/3DEXPERIENCELauncher.exe'
    executable(project / 'scripts/01-storage.sh',
               'print 01-storage.sh >> "$SW_SETUP_TEST_CALLS"\n'
               f'mkdir -p {shlex.quote(str(launcher.parent))}\n'
               f'touch {shlex.quote(str(launcher))}\n')
    mounted = subprocess.run(['zsh', str(project / 'setup.sh')], env=env, capture_output=True, text=True)
    assert mounted.returncode != 0 and 'already has the Launcher' in mounted.stderr
    assert calls.read_text().splitlines() == ['prerequisites', '01-storage.sh']

print('Passed: dry-run, active/installed refusal, ordering, parallel compile, kept prefix reuse/invalidation, failure propagation, config preservation and parallel dependencies.')
