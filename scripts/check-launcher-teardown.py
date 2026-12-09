#!/usr/bin/env python3
"""Exercise the CATSTART-exit and watchdog teardown paths without Wine."""
from pathlib import Path
import os
import shutil
import subprocess
import sys
import time
from tempfile import TemporaryDirectory

runner = Path(__file__).resolve().with_name("run-solidworks.sh")
with TemporaryDirectory(prefix='sw-teardown-') as tmp:
    root = Path(tmp).resolve()
    shutil.copy2(runner, root / runner.name)
    (root / 'tools').mkdir()
    scanner = root / 'tools/container-processes.py'
    shutil.copy2(runner.parent / 'tools' / scanner.name, scanner)
    shutil.copy2(runner.parent / 'tools/permission-notice.sh', root / 'tools/permission-notice.sh')
    (root / 'drive_c').mkdir()
    # An installed release for the launcher to find, and the real finder from env.sh.
    cad = root / 'drive_c/Program Files/Dassault Systemes/SOLIDWORKS 3DEXPERIENCE R2027x/SOLIDWORKS'
    cad.mkdir(parents=True)
    (cad / 'sldworks.exe').touch()
    real_env = (runner.parent / 'env.sh').read_text()
    finder = real_env[real_env.index('sw_cad_release() {'):]
    finder = finder[:finder.index('\n}\n') + 3]
    (root / 'env.sh').write_text("""
ROOT=$TEST_ROOT
WINE_APP=$ROOT
WINEPREFIX=$ROOT
export PATH="$ROOT:$PATH"
""" + finder)
    (root / 'pgrep').write_text('''#!/bin/zsh
if [[ "$TEST_CASE" == watchdog ]] && mkdir "$TEST_ROOT/seen" 2>/dev/null; then
    print 778
fi
if [[ "$TEST_CASE" == detached || "$TEST_CASE" == hung ]] && [[ ! -f "$TEST_ROOT/release-cad" ]]; then
    print 778
fi
[[ ! -f "$TEST_ROOT/release-foreign" ]] || exit 1
print 777
''')
    (root / 'lsof').write_text(r'''#!/bin/zsh
if [[ "$1" == -nP && "$TEST_CASE" == identity ]]; then
    printf 'p771\x00\nn%s\x00\nn%s\x00\n' "$TEST_ROOT/identity prefix/drive_c/data" "$TEST_ROOT/runtime with spaces/lib/wine.so"
    printf 'p772\x00\nn%s\x00\nn%s\x00\n' "$TEST_ROOT/identity prefix-other/drive_c/data" "$TEST_ROOT/runtime with spaces/lib/wine.so"
    printf 'p773\x00\nn%s\x00\nn%s\x00\n' "$TEST_ROOT/identity prefix/drive_c/data" "$TEST_ROOT/runtime with spaces-other/lib/wine.so"
    printf 'p774\x00\nn%s\x00\n' "$TEST_ROOT/identity prefix/drive_c/data"
    printf 'p775\x00\nn%s\x00\nn%s\x00\n' "$TEST_ROOT/identity prefix" "$TEST_ROOT/runtime with spaces/lib/wine.so"
    exit
fi
if [[ "$1" == -nP ]]; then
    touch "$TEST_ROOT/scanned"
    if [[ -n "$TEST_LEFTOVERS" && ! -f "$TEST_ROOT/stopped" ]]; then
        printf 'p901\x00\nn%s\x00\nn%s\x00\n' "$TEST_ROOT/drive_c" "$TEST_ROOT/Contents/Resources/wine/lib/ntdll.so"
    fi
    exit
fi
[[ "$1" == -a ]] || exit 1
if [[ "$3" == 778 ]]; then
    print -r -- "n$TEST_ROOT/drive_c/Program Files/SLDWORKS.exe"
else
    print -r -- "n$TEST_ROOT/another prefix/drive_c/Program Files/SLDWORKS.exe"
    touch "$TEST_ROOT/checked-foreign"
fi
''')
    (root / 'Contents/Resources/wine').mkdir(parents=True)
    (root / 'ps').write_text('''#!/bin/zsh
print -rl -- 'C:\\windows\\system32\\svchost.exe -k netsvcs' \\
  '/Volumes/Wine Staging.app/Contents/Resources/wine/bin/wineserver' "${(@f)TEST_LEFTOVERS}"
''')
    (root / 'curl').write_text('#!/bin/zsh\nexit 0\n')
    # Stands in for the macOS permission notice; it must be dismissed once wineboot finishes.
    (root / 'osascript').write_text('''#!/bin/zsh
trap 'touch "$TEST_ROOT/notice-dismissed"; exit 0' TERM
touch "$TEST_ROOT/notice"
for _ in {1..300}; do sleep .1; done
''')
    (root / 'wine').write_text('''#!/bin/zsh
case "$1:$2" in
    wineboot:*)
        # A pending macOS privacy prompt holds Wine's first startup until someone answers it.
        if [[ "$TEST_CASE" == launcher ]]; then
            for _ in {1..100}; do
                [[ -f "$TEST_ROOT/notice" ]] && exit 0
                sleep .05
            done
            exit 1
        fi
        ;;
    *ExistingCad.exe:--end-hung)
        # CAD hung without a window; ending it is all that lets the session end.
        [[ "$TEST_CASE" == hung ]] || exit 2
        print end-hung >> "$TEST_ROOT/calls"
        touch "$TEST_ROOT/release-cad"
        exit 0
        ;;
    *CATSTART.exe:*)
        if [[ "$TEST_CASE" == detached || "$TEST_CASE" == hung ]]; then
            touch "$TEST_ROOT/catstart-returned"
            exit 0
        fi
        if [[ "$TEST_CASE" == watchdog ]]; then
            for _ in {1..200}; do
                [[ -f "$TEST_ROOT/waiter" ]] && exit 37
                sleep .05
            done
            exit 96
        fi
        for _ in {1..100}; do
            [[ -f "$TEST_ROOT/checked-foreign" ]] && break
            sleep .05
        done
        [[ -f "$TEST_ROOT/checked-foreign" ]] || exit 98
        touch "$TEST_ROOT/release-foreign"
        sleep 2.5
        [[ ! -f "$TEST_ROOT/waiter" ]] || exit 99
        exit 37
        ;;
    wineserver:*)
        print erroneous-wine-wrapper >> "$TEST_ROOT/calls"
        exit 1
        ;;
esac
''')
    (root / 'wineserver').write_text('''#!/bin/zsh
case "$1" in
    -w)
        if [[ -n "$SW_SIGNIN_SESSION" && ! -f "$SW_SIGNIN_SESSION/stopped" ]]; then
            print monitor-still-running >> "$TEST_ROOT/calls"
        fi
        print wait >> "$TEST_ROOT/calls"
        touch "$TEST_ROOT/waiter"
        for _ in {1..160}; do
            [[ -f "$TEST_ROOT/stopped" ]] && exit 0
            sleep .05
        done
        exit 97
        ;;
    -k)
        print stop >> "$TEST_ROOT/calls"
        touch "$TEST_ROOT/stopped"
        ;;
esac
''')
    for name in ['pgrep', 'curl', 'lsof', 'wine', 'wineserver', 'osascript', 'ps']:
        (root / name).chmod(0o755)
    env = dict(os.environ, TEST_ROOT=str(root), SW_TENANT='fixture',
               SW_SHUTDOWN_GRACE='3', SW_SESSION_GRACE='2',
               SW_PERMISSION_NOTICE_DELAY='1', SW_CAD_PROBE=str(root / 'ExistingCad.exe'),
               SW_CAD_PROBE_INTERVAL='0')
    (root / 'ExistingCad.exe').touch()
    runtime = root / 'runtime with spaces'
    result = subprocess.run([sys.executable, str(scanner), str(root / 'identity prefix'), str(runtime)],
                            env=dict(env, TEST_CASE='identity', PATH=f"{root}{os.pathsep}{env['PATH']}"),
                            capture_output=True, text=True, check=True)
    assert result.stdout.splitlines() == ['771', '775'], result.stdout
    # What is left after CAD exits: only its background services, or also something to wait for.
    service = r'C:\Program Files\Dassault Systemes\Visualize\SWVisualize.Queue.Server.exe'
    cases = [('watchdog', '', ['wait', 'stop']), ('launcher', '', ['wait', 'stop']), ('detached', '', ['wait', 'stop']),
             ('detached', service, ['stop', 'wait']),
             ('detached', service + '\n' + r'C:\windows\regedit.exe', ['wait', 'stop']),
             # A CAD that hung while quitting is ended; then the session ends as after a quit.
             ('hung', service, ['end-hung', 'stop', 'wait'])]
    for number, (test_case, leftovers, expected_calls) in enumerate(cases):
        session = root / f'{number}-{test_case}'
        session.mkdir()
        case_env = dict(env, TEST_CASE=test_case, SW_SIGNIN_SESSION=str(session),
                        TEST_LEFTOVERS=leftovers, SW_LAUNCHER_CLOSING=str(session / 'closing'))
        with subprocess.Popen(['/bin/zsh', '-c', '''
for _ in {1..200}; do
    if [[ -f "$SW_SIGNIN_SESSION/stop" ]]; then
        sleep .3
        touch "$SW_SIGNIN_SESSION/stopped"
        exit
    fi
    sleep .05
done
exit 1
'''], env=case_env) as monitor:
            with subprocess.Popen(['/bin/zsh', str(root / runner.name)], env=case_env) as result:
                try:
                    if test_case == 'detached':
                        deadline = time.monotonic() + 5
                        while not (root / 'catstart-returned').exists() and time.monotonic() < deadline:
                            time.sleep(.05)
                        assert (root / 'catstart-returned').exists()
                        time.sleep(1)
                        assert result.poll() is None and not (session / 'stop').exists()
                        assert not (root / 'waiter').exists()
                        # CAD is still running, so a click on the app must not start another.
                        assert not (session / 'closing').exists()
                        (root / 'release-cad').touch()
                    assert result.wait(timeout=16) == (0 if test_case in ('detached', 'hung') else 37)
                finally:
                    if result.poll() is None:
                        result.kill()
            assert monitor.wait(timeout=2) == 0
        if test_case in ('detached', 'hung'):
            assert (session / 'closing').exists()
        assert not list((root / 'logs').glob('.container-teardown.*'))
        assert (root / 'scanned').exists()
        # Only the stalled wineboot shows the notice, and finishing wineboot dismisses it.
        assert (root / 'notice').exists() == (test_case == 'launcher'), test_case
        for _ in range(40):
            if (root / 'notice-dismissed').exists() == (test_case == 'launcher'):
                break
            time.sleep(.05)
        assert (root / 'notice-dismissed').exists() == (test_case == 'launcher'), test_case
        calls = (root / 'calls').read_text() if (root / 'calls').exists() else ''
        assert calls.splitlines() == expected_calls, (test_case, calls)
        for name in ['calls', 'waiter', 'stopped', 'checked-foreign', 'release-foreign', 'scanned',
                     'notice', 'notice-dismissed', 'seen', 'release-cad', 'catstart-returned']:
            path = root / name
            path.rmdir() if path.is_dir() else path.unlink(missing_ok=True)
    print('A stalled wineboot showed and then dismissed the permission notice. The watchdog, launcher failure and detached CAD exit paths each stopped the monitor before draining the correct prefix through native wineserver. A CAD that hung while quitting was ended, and the session ended with it.')
