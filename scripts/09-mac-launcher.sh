#!/bin/zsh
# Build a local Finder shortcut; keep the checkout and its local config in place.
set -eu
case "${1:-}" in ''|--test) ;; *) print -u2 'usage: 09-mac-launcher.sh [--test]'; exit 2;; esac
python3 - "${1:-}" "${0:A:h}" <<'PY'
from pathlib import Path
import importlib.util
import os
import plistlib
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory
fresh = sys.argv[1] == '--test'
scripts = Path(sys.argv[2]).resolve()
project = scripts.parent
name = 'SolidWorks Fresh' if fresh else 'SolidWorks'
identifier = 'local.solidworks-wine.launcher' + ('.fresh' if fresh else '')
destination = Path.home() / 'Applications' / (name + '.app')
destination.parent.mkdir(parents=True, exist_ok=True)
# Earlier releases called it "SolidWorks (Wine)".
old_destination = destination.with_name(name + ' (Wine).app')


def is_ours(bundle):
    try:
        with (bundle / 'Contents/Info.plist').open('rb') as info:
            return not bundle.is_symlink() and plistlib.load(info).get('CFBundleIdentifier') == identifier
    except (OSError, ValueError, plistlib.InvalidFileException):
        return False


if destination.exists() and not is_ours(destination):
    sys.exit(f'Another app is already at {destination}; move it and try again.')
staging = TemporaryDirectory(prefix='.solidworks-launcher-', dir=destination.parent)
app = Path(staging.name) / destination.name
mac = app / 'Contents/MacOS'
mac.mkdir(parents=True, exist_ok=True)
runtime = app / 'Contents/Resources/runtime'
for relative in ('env.sh', 'run-solidworks.sh', '10-fresh-signin.sh', 'tools/signin-monitor.py','tools/launch-once.py','tools/intel-renderer.py',
                 'tools/container-processes.py', 'tools/permission-notice.sh', 'tools/ConfirmDialog.cs', 'tools/WebViewWindow.cs',
                 'tools/WinInput.cs', 'tools/ExistingCad.cs'):
    dst = runtime / 'scripts' / relative
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes((scripts / relative).read_bytes())
    dst.chmod(0o755)
code = '''#!/bin/zsh
set -eu
umask 077
mkdir -p "$HOME/Library/Logs/SolidWorksWine"
exec >> "$HOME/Library/Logs/SolidWorksWine/@LOG@-launcher.log" 2>&1
print -r -- "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ') Starting SolidWorks @LOG@ launcher"
unset SW_VOL SW_PREFIX SW_IMAGE SW_BUILD SW_PREPARE_LOCAL_WINE SW_GRAPHICS SW_VIEWPORT_FIX SW_OPENGL_GDI SW_BUTTON_CAPTURE_GUARD SW_PROJECT_ROOT SW_LOG_DIR
unset WINEDLLOVERRIDES SW_REPORT_STANDARD_INTEGRITY WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS WINE_D3D_CONFIG
export SW_PROJECT_ROOT="${0:A:h}/runtime"
export SW_CONFIG_FILE=@CONFIG@
if [[ -d "${SW_CONFIG_FILE:h}/.sw-update-lock" ]]; then
  print -u2 'A SolidWorks update is in progress. Open the app again when it finishes.'
  exit 1
fi
export SW_IMAGE=@MAIN_IMAGE@
_sw_launcher_image_default=@IMAGE@
source "$SW_PROJECT_ROOT/scripts/env.sh"
@FRESH@
if [[ ! -d "$VOL" ]]; then
  hdiutil attach -nobrowse -mountpoint "$VOL" "$IMAGE"
fi
[[ -x "$WINE_APP/Contents/Resources/wine/bin/wine" ]] || { print -u2 'The selected image is missing its Wine runtime; complete setup first.'; exit 1; }
export SW_LOG_DIR="$HOME/Library/Logs/SolidWorksWine/@LOG@-runtime"
exec "$SW_PROJECT_ROOT/scripts/10-fresh-signin.sh"
'''
code = code.replace('@LOG@', 'fresh' if fresh else 'main')
code = code.replace('@CONFIG@', shlex.quote(str(project/'config.local.zsh')))
code = code.replace('@MAIN_IMAGE@', shlex.quote(str(project/'swwine.sparsebundle')))
code = code.replace('@IMAGE@', shlex.quote(str(project/('swwine-test.sparsebundle' if fresh else 'swwine.sparsebundle'))))
fresh_config = r'''# Keep account/region settings, but isolate all main storage/prefix selectors.
_sw_launcher_main_prefix="$WINEPREFIX"
_sw_launcher_main_image="$IMAGE"
export SW_VOL="${SW_TEST_VOL:-/Volumes/SWWineT}"
export SW_PREFIX="${SW_TEST_PREFIX:-$SW_VOL/prefix-$WINE_VERSION}"
export SW_IMAGE="${SW_TEST_IMAGE:-$_sw_launcher_image_default}"
# Subsequent env.sh calls must not reload the main selectors over these values.
export SW_CONFIG_FILE=/dev/null
source "$SW_PROJECT_ROOT/scripts/env.sh"
if [[ "${WINEPREFIX:A}" == "${_sw_launcher_main_prefix:A}" || "$WINEPREFIX" -ef "$_sw_launcher_main_prefix" ]]; then
  print -u2 'The fresh shortcut must use a different prefix from the main installation.'
  exit 1
fi
if [[ "${IMAGE:A}" == "${_sw_launcher_main_image:A}" || "$IMAGE" -ef "$_sw_launcher_main_image" ]]; then
  print -u2 'The fresh shortcut must use a different disk image from the main installation.'
  exit 1
fi
'''
code = code.replace('@FRESH@', fresh_config if fresh else '')
(app/'Contents/Resources/launch.sh').write_text(code)
subprocess.run(['/usr/bin/xcrun', 'swiftc', '-O', str(scripts/'tools/MacLauncher.swift'),
                '-o', str(mac/'launch')], check=True)
# The icon is SOLIDWORKS' own, read from the installed program (it is the vendor's, so it isn't
# shipped here). Without the disk image mounted, take the copy the Wine-side SolidWorks app keeps
# outside it, or the icon the earlier build found.
def installation():
    # The main installation's: the icon is the same for the test shortcut.
    environment = dict(os.environ, SW_CONFIG_FILE=str(project / 'config.local.zsh'))
    result = subprocess.run(['/bin/zsh', '-c', 'source "$1/env.sh" && print -r -- "$WINEPREFIX" && print -r -- "$WINE_APP"',
                             'env', str(scripts)], env=environment, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    lines = result.stdout.splitlines()
    return [Path(line) for line in lines] if result.returncode == 0 and len(lines) == 2 and all(lines) else [None, None]


icon_file = app / 'Contents/Resources/AppIcon.icns'
spec = importlib.util.spec_from_file_location('named_app', scripts / 'tools/named-app.py')
named_app = importlib.util.module_from_spec(spec)
spec.loader.exec_module(named_app)
prefix, wine_app = installation()
if not (prefix and named_app.icon(prefix, icon_file)):
    copies = [destination / 'Contents/Resources/AppIcon.icns'] if is_ours(destination) else []
    if wine_app:
        copies.insert(0, wine_app / 'Contents/Resources/wine/lib/wine/x86_64-unix' / named_app.FOLDER /
                      (named_app.NAME + '.app') / 'Contents/Resources/AppIcon.icns')
    copy = next((path for path in copies if path.is_file()), None)
    if copy:
        icon_file.write_bytes(copy.read_bytes())
icon = {'CFBundleIconFile': 'AppIcon.icns'} if icon_file.is_file() else {}
with (app/'Contents/Info.plist').open('wb') as out:
    plistlib.dump({**icon, 'CFBundleExecutable':'launch',
                  'CFBundleIdentifier':identifier,
                  'CFBundleName':name, 'CFBundleDisplayName':name,
                  'CFBundlePackageType':'APPL', 'CFBundleVersion':'3',
                  # Only SolidWorks itself belongs in the Dock. Without this, opening the launcher
                  # again while it runs gives it a second icon.
                  'LSUIElement':True,
                  'CFBundleShortVersionString':'0.1.2', 'LSMinimumSystemVersion':'10.15',
                  'NSDocumentsFolderUsageDescription':'SOLIDWORKS uses your Documents folder for models and templates.',
                  'NSNetworkVolumesUsageDescription':'SOLIDWORKS needs access to its Windows disk image.',
                  'NSRemovableVolumesUsageDescription':'SOLIDWORKS runs from its mounted Windows disk image.'},out)
# A signature that stays the same lets macOS remember its privacy answers across rebuilds.
subprocess.run(['/bin/zsh', str(scripts / 'tools/sign-app.zsh'), str(app)], check=True)
subprocess.run(['/usr/bin/codesign', '--verify', '--strict', str(app)], check=True)
# Replace the contents rather than the folder, so a Dock shortcut to it keeps working, and rename
# an earlier release's app so that only one is left.
if is_ours(old_destination):
    if destination.exists():
        old_destination.rename(Path(staging.name) / 'old.noindex')
    else:
        old_destination.rename(destination)
if destination.exists():
    previous = Path(staging.name) / 'previous'
    (destination / 'Contents').rename(previous)
    try:
        (app / 'Contents').rename(destination / 'Contents')
    except OSError:
        previous.rename(destination / 'Contents')
        raise
else:
    app.rename(destination)
staging.cleanup()
print(destination)
PY
