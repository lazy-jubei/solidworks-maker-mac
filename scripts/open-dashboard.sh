#!/bin/zsh
# Open the dashboard in a private browser that identifies as Windows, so it offers Install.
# Uses a pinned local Chrome for Testing with a temporary profile.
# --use-mock-keychain stops macOS asking for your keychain password. The profile is deleted on exit,
# and stopping this script closes the browser.
# Only needed once per account: after that, 07-install-offline.sh needs no browser.
# Usage: open-dashboard.sh <dashboard url>
set -eu
source "${0:A:h}/env.sh"
CFT_VERSION="162.0.8222.0"
# Select the native browser even if this script runs under Rosetta on Apple Silicon.
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]]; then
  CFT_PLATFORM=mac-arm64
  CFT_SHA=5d7219ce1f09b03a20d68fcb61642e6862d03793b2497d3c39e40bfadcbc8ab2
else
  case "$(uname -m)" in
    x86_64)
      CFT_PLATFORM=mac-x64
      CFT_SHA=1d238d5497d65801f17c0f4d524a1e1815b3d71a437f7bd0672d099fbacf3475 ;;
    *) print -u2 'The dashboard browser requires an Intel or Apple Silicon Mac.'; exit 1 ;;
  esac
fi
D="$SW_LOCAL_SUPPORT/browser.noindex/$CFT_VERSION"
ZIP="$CACHE/chrome-for-testing/$CFT_VERSION/chrome-$CFT_PLATFORM.zip"
APP="$D/chrome-$CFT_PLATFORM/Google Chrome for Testing.app"
UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/162.0.0.0 Safari/537.36'
if [[ ! -x "$APP/Contents/MacOS/Google Chrome for Testing" ]]; then
  mkdir -p "$D"
  staging="$(mktemp -d "$D/unpack.XXXXXXXX")"
  trap '/bin/rm -rf -- "$staging"' EXIT
  if [[ ! -f "$ZIP" ]] || ! printf '%s  %s\n' "$CFT_SHA" "$ZIP" | shasum -a 256 -c - >/dev/null; then
    ZIP="$staging/chrome.zip"
    curl --proto '=https' -fL --retry 3 -o "$ZIP" "https://storage.googleapis.com/chrome-for-testing-public/$CFT_VERSION/$CFT_PLATFORM/chrome-$CFT_PLATFORM.zip"
    printf '%s  %s\n' "$CFT_SHA" "$ZIP" | shasum -a 256 -c -
  fi
  ditto -xk "$ZIP" "$staging"
  extracted="$staging/chrome-$CFT_PLATFORM/${APP:t}"
  # Chrome for Testing ships an ad hoc-signed executable without a sealed app bundle.
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$extracted/Contents/Info.plist")" == "$CFT_VERSION" ]]
  mkdir -p "${APP:h}"
  if [[ -e "$APP" && ! -x "$APP/Contents/MacOS/Google Chrome for Testing" ]]; then
    mv "$APP" "$staging/previous"
  fi
  if ! mv -n "$extracted" "${APP:h}"; then
    [[ ! -e "$staging/previous" || -e "$APP" ]] || mv "$staging/previous" "$APP"
    exit 1
  fi
  /bin/rm -rf -- "$staging"
  trap - EXIT
fi
# The installer passes one profile for the whole install (SW_DASHBOARD_PROFILE), so a sign-in
# can carry over when it closes Chrome during setup and opens it again at the Install step. It
# deletes that profile itself; a profile made here is deleted on exit.
PROFILE="${SW_DASHBOARD_PROFILE:-}"
own_profile=0
if [[ -z "$PROFILE" ]]; then PROFILE="$(mktemp -d /private/tmp/dashboard-profile.XXXXXX)"; own_profile=1; fi
browser=''
# Stopping this script (the installer does when it no longer needs the browser) closes it.
trap 'if [[ -n "$browser" ]]; then kill "$browser" 2>/dev/null; wait "$browser" 2>/dev/null; fi; if (( own_profile )); then rm -rf "$PROFILE"; fi' EXIT
trap 'set +e; exit 143' HUP INT TERM
# Don't offer to keep the account password: with the mock keychain it wouldn't be protected.
mkdir -p "$PROFILE/Default"
print -r -- '{"credentials_enable_service":false,"profile":{"password_manager_enabled":false}}' > "$PROFILE/Default/Preferences"
extensions="${0:A:h}/tools/windows-identity"
# SW_DASHBOARD_STEPS: the installer's current step, shown in a bar along the bottom of the page,
# because Chrome opens on top of the installer window and hides its instructions.
if [[ -n "${SW_DASHBOARD_STEPS:-}" ]]; then
  rm -rf -- "$PROFILE/installer-steps"
  cp -R "${0:A:h}/tools/installer-steps" "$PROFILE/installer-steps"
  python3 -c 'import json,sys; print("const SW_STEPS = " + json.dumps(sys.argv[1]) + ";")' "$SW_DASHBOARD_STEPS" \
    > "$PROFILE/installer-steps/steps-text.js"
  extensions+=",$PROFILE/installer-steps"
fi
# Place the window on the main display. With a new profile Chrome otherwise picks its own spot,
# which with displays arranged around the main one can be off every screen.
window_geometry() {
  local geometry
  geometry="$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit")
    const s = $.NSScreen.screens.objectAtIndex(0), f = s.frame, v = s.visibleFrame, m = 40
    const w = Math.round(Math.min(1400, v.size.width - 2 * m)), h = Math.round(Math.min(1100, v.size.height - 2 * m))
    const x = Math.round(v.origin.x + (v.size.width - w) / 2), y = Math.round(f.size.height - v.origin.y - v.size.height + m)
    w >= 600 && h >= 400 ? [x, y, w, h].join(" ") : ""' 2>/dev/null)" || geometry=''
  [[ "$geometry" =~ '^-?[0-9]+ -?[0-9]+ [0-9]+ [0-9]+$' ]] || geometry='60 60 1100 760'
  local parts=(${=geometry})
  print -r -- "--window-position=$parts[1],$parts[2]" "--window-size=$parts[3],$parts[4]"
}
# Launch through `open -g` so the browser does not come to the foreground and
# steal the user's active window; the window still opens on the main display.
open -g -a "$APP" --args --use-mock-keychain --no-first-run --no-default-browser-check \
  --user-data-dir="$PROFILE" --user-agent="$UA" --load-extension="$extensions" ${=$(window_geometry)} "$1"
# `open` returns at once, so find Chrome's main process (helpers lack --user-agent)
# and watch it: the EXIT trap above closes it when this script stops.
for _ in {1..100}; do
  browser="$(pgrep -f -- "--user-data-dir=$PROFILE --user-agent=" | head -1)"
  [[ -n "$browser" ]] && break
  sleep 0.1
done
[[ -n "$browser" ]] || { print -u2 'Chrome did not start'; exit 1; }
while kill -0 "$browser" 2>/dev/null; do sleep 0.5; done
