#!/bin/zsh
# Interactive installation into a new Wine prefix (any previous one is deleted first).
# Credentials are entered only in vendor windows.
# In a desktop session this opens the installer window (see tools/installer-ui.zsh),
# which runs this script again inside it; otherwise prompts are dialogs or Terminal.
set -eu
source "${0:A:h}/env.sh"
source "${0:A:h}/tools/installer-ui.zsh"
mkdir -p "$ROOT/logs"
if [[ "$installer_ui" == window ]]; then
  if installer_open_window; then
    print 'The installer window is open. You can close this Terminal window.'
    exit 0
  fi
  installer_ui=dialogs
fi
if [[ "$installer_ui" != app ]]; then
  [[ -r /dev/tty ]] || { print -u2 'Run this installer in Terminal.'; exit 1; }
  exec </dev/tty
fi
stage='starting'
trust_watcher=''
dashboard=''
wine_started=0
shortcut="$WINEPREFIX/drive_c/users/Public/Desktop/SOLIDWORKS Design.lnk"
wineserver_bin="$WINE_APP/Contents/Resources/wine/bin/wineserver"
# The dashboard browser (Chrome) is only needed until SolidWorks is installed; never leave it
# behind. Its pid is kept in a file so a prompt running in $(...) can relaunch it too.
browser_pidfile="$ROOT/logs/dashboard-browser.pid"
rm -f -- "$browser_pidfile"
# One Chrome profile for the whole install, so a sign-in can carry over to the Install step.
export SW_DASHBOARD_PROFILE="$(mktemp -d /private/tmp/dashboard-profile.XXXXXX)"
# dashboard_steps: the instructions shown along the bottom of the Chrome page for the current step.
dashboard_steps=''
open_browser() {
  # Chrome logs a lot; keep it out of the installer's own messages.
  # Detached (&!): closing it goes through its pid, and as a job of this shell every $(...)
  # subshell in the waiting loops would inherit it and could be left waiting for it on quit.
  SW_DASHBOARD_STEPS="$dashboard_steps" "$ROOT/scripts/open-dashboard.sh" "$dashboard" < /dev/null >> "$ROOT/logs/dashboard-browser.log" 2>&1 &!
  print -r -- $! > "$browser_pidfile"
}
# The window's Relaunch Chrome button (installer-ui.zsh calls this for the Launcher download).
installer_reopen_browser() {
  local pid=''
  [[ -f "$browser_pidfile" ]] && pid="$(<"$browser_pidfile")"
  if [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then open_browser; fi
}
close_dashboard() {
  local pid=''
  [[ -f "$browser_pidfile" ]] && pid="$(<"$browser_pidfile")"
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    # Wait for it to close Chrome (it may not be this shell's child).
    for _ in {1..50}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
  fi
  rm -f -- "$browser_pidfile"
}
# Stopping setup also stops the Wine it started (the Launcher service), so nothing is left
# running and the next attempt can start cleanly. After success SOLIDWORKS keeps running.
stop_wine() {
  if (( wine_started )); then wineserver -k 2>/dev/null || true; wine_started=0; fi
}
install_text='1. In the Chrome window, sign in to your SolidWorks Maker account if asked.
2. Click Install next to SOLIDWORKS Design.
3. If Chrome asks to allow access to the Launcher or devices on your network, click Allow.
4. If the SolidWorks installer does not open within a minute, click Install again.
5. Follow the SolidWorks installer when it opens.'
# Windows programs that run in the background of any prefix, never the SOLIDWORKS installer.
background_programs=(services winedevice svchost plugplay rpcss explorer conhost start wineboot
  rundll32 winemenubuilder mscorsvw ngen microsoftedgeupdate msedgewebview2 tabtip
  3dexperiencelauncher 3dexperiencelaunchersystray 3dexperiencelauncherbackbone
  # This installer's own helper (it answers the Launcher's trust prompt).
  confirmdialog
  # Auto-start prefix services (system.reg Type 0x10, Start 2) that outlive the vendor
  # installer; without them the installer_programs wait would never drain.
  fnplicensingservice64 swvisualize.queue.server)
# installer_programs: prints "<pid> <program.exe>" for each foreground Windows program running
# in this Wine prefix. Other Wine installations on the Mac are told apart by their open files.
installer_programs() {
  local pid cmd name
  ps -axo pid=,command= | while read -r pid cmd; do
    [[ "$cmd" == [A-Za-z]:\\* ]] || continue
    name="${${cmd%%.[eE][xX][eE]*}##*\\}"
    (( ${background_programs[(Ie)${name:l}]} )) && continue
    lsof -p "$pid" -Fn 2>/dev/null | grep -qF -- "$WINEPREFIX/" || continue
    print -r -- "$pid $name.exe"
  done
}
# Requests the Launcher has received from a web page (its service log records each one).
launcher_requests() {
  local logs="$WINEPREFIX/drive_c/ProgramData/DassaultSystemes/3DEXPERIENCELauncher/logs/3DEXPERIENCELauncher_service"
  local files=("$logs"/*(N.))
  if (( ! ${#files} )); then print 0; return; fi
  cat -- "${files[@]}" < /dev/null 2>/dev/null | grep -c 'Request caught with URL' || true
}
# Clicking Install SolidWorks starts the Launcher's INSTALL function. (Loading the dashboard also
# sends "function" requests, but those only look for existing installs.)
launcher_install_clicks() {
  local logs="$WINEPREFIX/drive_c/ProgramData/DassaultSystemes/3DEXPERIENCELauncher/logs/3DEXPERIENCELauncher_service"
  local files=("$logs"/*(N.))
  if (( ! ${#files} )); then print 0; return; fi
  cat -- "${files[@]}" < /dev/null 2>/dev/null | grep -c '#* INSTALL #FUNCTION STARTED#' || true
}
# Clicking Install SolidWorks makes the Launcher ask whether to trust the platform's server.
# Answer Always, but only for the Launcher's own trust prompt naming a 3dexperience.3ds.com
# server (the host can't contain another dot, so a look-alike URL doesn't match).
launcher_trust_pattern='re:trusted third party\.\s+https://[a-z0-9-]+\.3dexperience\.3ds\.com(/\S*)?\s+Please confirm'
watch_launcher_trust() {
  # Runs in the background: drop the installer's own exit handling, so stopping it only
  # stops this loop (and can't run the installer's cleanup or keep its output open).
  trap - EXIT
  trap 'set +e; exit 0' HUP INT TERM
  while true; do
    wine "$VOL/tools/ConfirmDialog.exe" '3DEXPERIENCE Launcher' "$launcher_trust_pattern" Always \
      < /dev/null 2>/dev/null | grep '^clicked' >> "$ROOT/logs/launcher-trust.log" || true
    sleep "${SW_WATCH_INTERVAL:-3}"
  done
}
# App mode: two steps the script follows by itself, with no Continue button. "Start from
# Chrome" waits for the dashboard to start the SOLIDWORKS installer; "Install SOLIDWORKS"
# lasts while the installer runs, and ends once SOLIDWORKS is installed and it has closed.
await_solidworks_app() {
  local start_title='Install SolidWorks from Chrome'
  local start_text='1. In the Chrome window, sign in to your SolidWorks Maker account if asked.
2. Click Install next to SOLIDWORKS Design.
3. If Chrome asks to allow access to the Launcher or devices on your network, click Allow.
4. If the SolidWorks installer does not open within a minute, click Install again.

This step continues on its own when the installer opens.'
  local phase=start found program requests0 requests noted=0 gone=0 clicks0 clicked=0
  requests0="$(launcher_requests)"
  clicks0="$(launcher_install_clicks)"
  installer_stage start 'waiting for you in Chrome'
  installer_emit wait "$start_title" "$start_text" 'Waiting for you to click Install next to SOLIDWORKS Design.' browser
  local reply
  while true; do
    # The window's Relaunch Chrome button arrives while this step is waiting.
    if read -r -t 0 reply && [[ "$reply" == @@relaunch ]]; then installer_reopen_browser; fi
    # Until Install SolidWorks has been clicked, nothing else counts as the installer starting.
    if (( ! clicked )) && (( $(launcher_install_clicks) > clicks0 )); then
      # The click is also a request, so skip the earlier "connected, click Install" note.
      clicked=1 noted=1
      installer_notify 'Install was clicked. Waiting for the SolidWorks installer to open. If it does not open within a minute, click Install again.'
    fi
    found=''
    if (( clicked )) || [[ "$phase" != start ]]; then found="$(installer_programs | head -n 1)"; fi
    program="${found#* }"
    if [[ -n "$found" ]]; then
      gone=0
      if [[ "$phase" == start ]]; then
        phase=installing
        installer_stage solidworks 'installing SolidWorks'
        installer_emit wait 'Installing SolidWorks' "In the SolidWorks installer window, click Next on each page (the choices it shows are fine), then Install. It downloads several gigabytes, so this can take a while.

This step continues on its own when the installer is done." "Running $program"
      elif [[ -f "$shortcut" ]]; then
        installer_notify 'SolidWorks is installed. Close the installer window to continue.'
      fi
    elif [[ -f "$shortcut" ]]; then
      return 0
    elif [[ "$phase" == installing ]]; then
      # Installers hand over between programs; only a lasting absence means it closed.
      if (( ++gone >= 7 )); then
        phase=start gone=0 clicked=0 clicks0="$(launcher_install_clicks)"
        installer_stage start 'waiting for you in Chrome'
        installer_emit wait "$start_title" "$start_text" 'The installer closed before SolidWorks finished installing. Click Install again.' browser
      fi
    elif (( ! noted )); then
      requests="$(launcher_requests)"
      if (( requests > requests0 )); then
        noted=1
        installer_notify 'Chrome is connected to the Launcher. Click Install next to SOLIDWORKS Design.'
      fi
    fi
    sleep "${SW_WATCH_INTERVAL:-3}"
  done
}
trap 'rc=$?; if [[ -n "$trust_watcher" ]]; then kill "$trust_watcher" 2>/dev/null || true; fi; close_dashboard; /bin/rm -rf -- "$SW_DASHBOARD_PROFILE"; if (( rc != 0 )); then stop_wine; fi; if (( rc != 0 && rc != 130 )); then installer_failed "$stage"; fi' EXIT
# set +e: with errexit on, zsh skips the EXIT trap after an exit from a signal trap that
# fires inside a function (such as the waiting loops), leaving Chrome and the watcher running.
trap 'set +e; exit 130' HUP INT TERM

# Every run installs into a new Wine prefix: the previous one is deleted first. The Wine
# build stays cached on the Mac, and a clean prepared prefix is kept on the disk image,
# so a reinstall only copies it. The hands-on steps (sign in, download the Launcher) come
# first, so the long preparation can then run unattended.
installer_stage launcher 'checking for an earlier install'
if [[ -d "$IMAGE" ]]; then "$ROOT/scripts/01-storage.sh"; fi
welcome='This installs SolidWorks Maker on your Mac.

You only need to do two things, each in a Chrome window that opens only then:
1. At the start, sign in to your SolidWorks Maker account and download the 3DEXPERIENCE Launcher. This is skipped if you already downloaded it.
2. At the end, sign in if asked and click Install next to SOLIDWORKS Design.

Everything in between runs on its own. Preparing Wine takes 20–40 minutes the first time; SolidWorks itself then takes about an hour to download and install.'
if [[ -f "$shortcut" ]]; then
  if [[ "${SW_INSTALLER_REINSTALL:-0}" != 1 ]]; then
    choice="$(installer_existing_choice)"
    if [[ "$choice" == uninstall ]]; then
      installer_uninstall "$ROOT"
      if [[ "$installer_ui" == app ]]; then
        installer_emit finished 'SolidWorks Maker was uninstalled. Everything removed is in the Trash until you empty it.'
      else
        installer_message 'SolidWorks Maker was uninstalled. Everything removed is in the Trash until you empty it.' 'Close'
      fi
      exit 0
    fi
    if [[ "$choice" != reinstall ]]; then
      installer_stage components 'updating the installer and the SolidWorks app'
      SW_INSTALL_DIR="$ROOT" zsh "$ROOT/install.sh" --update
      if [[ "$choice" == update-wine ]]; then
        installer_stage components 'updating Wine patches and graphics'
        result=0
        zsh "$ROOT/scripts/update-wine.sh" || result=$?
        if (( result == 20 )); then
          export SW_INSTALLER_REINSTALL=1
          exec zsh "$ROOT/scripts/install-guided.sh"
        fi
        (( result == 0 )) || exit "$result"
      fi
      installer_stage finish 'update complete'
      if [[ "$installer_ui" == app ]]; then
        installer_emit finished 'Update complete. Your SOLIDWORKS installation, settings and CAD files were kept. Open SolidWorks from Applications.'
      else
        installer_message 'Update complete. Open SolidWorks from Applications.' 'Close'
      fi
      exit 0
    fi
  fi
  installer_message "SolidWorks is already installed. Reinstalling deletes it, along with any files saved inside it, and installs everything again.

Quit SolidWorks first. To just open it, quit this installer and open SolidWorks from Applications." 'Delete and Reinstall' 'Reinstall SolidWorks?'
else
  installer_welcome "$welcome"
fi

# Chrome is only open while you need it: to download the Launcher (skipped when it's already
# downloaded) and at the end to click Install SolidWorks. Setup runs in between without it.
: > "$ROOT/logs/dashboard-browser.log"
launcher_found=''
if [[ -f "${SW_LAUNCHER_MSI:-$HOME/Downloads/3DEXPERIENCELauncher.msi}" || -f "$CACHE/installers/3DEXPERIENCELauncher.msi" ]]; then
  dashboard="$SW_MAKERS_URL"
  launcher_found=found
else
  installer_stage launcher 'opening Chrome'
  dashboard="$(installer_ask_dashboard)"
  dashboard_steps='Sign in to your SolidWorks Maker account, then download the 3DEXPERIENCE Launcher. The installer continues when the download is done.'
  open_browser
fi
installer_stage launcher 'waiting for the Launcher download'
msi="$(installer_choose_msi $launcher_found)"
close_dashboard
mkdir -p "$CACHE/installers"
destination="$CACHE/installers/3DEXPERIENCELauncher.msi"
if [[ "${msi:A}" != "${destination:A}" ]]; then
  # Reading Downloads makes macOS ask once for this installer, and the copy waits on that prompt.
  installer_stage launcher 'copying the Launcher'
  installer_notify 'If macOS asks to allow access to your Downloads folder, click Allow.'
  cp "$msi" "$destination"
fi

if [[ -e "$WINEPREFIX" ]]; then
  installer_stage wine 'removing the previous install'
  # Only ever delete something that is recognisably a Wine prefix.
  [[ -d "$WINEPREFIX/drive_c" ]] || { print -u2 "Not deleting $WINEPREFIX: it does not look like a Wine prefix."; exit 1; }
  if [[ -x "$wineserver_bin" ]]; then
    WINEPREFIX="$WINEPREFIX" "$wineserver_bin" -k 2>/dev/null || true
    WINEPREFIX="$WINEPREFIX" "$wineserver_bin" -w 2>/dev/null || true
  fi
  rm -rf -- "$WINEPREFIX"
fi
rm -rf -- "$CACHE/install-state"
wine_started=1
installer_stage wine 'preparing Wine'
installer_notify 'You can leave this running.'
"$ROOT/setup.sh"
source "${0:A:h}/env.sh"
installer_notify 'Wine is ready.'
installer_stage components 'installing the 3DEXPERIENCE Launcher'
"$ROOT/scripts/04-launcher.sh"
installer_stage components 'installing WebView2'
"$ROOT/scripts/05-webview2.sh"
installer_stage components 'applying Wine settings'
"$ROOT/scripts/06-settings.sh"
wineserver -k
wineserver -w
# Before the SOLIDWORKS installer runs, so its windows belong to an app bundle that
# accessibility tools can address (this runs again at the end, for the SolidWorks icon).
installer_stage components 'naming the Wine apps'
"$ROOT/scripts/install-named-app.sh" || print -u2 'Continuing without named Wine apps.'
installer_stage components 'installing graphics support'
"$ROOT/scripts/install-dxmt.sh" --webview-only
installer_stage components 'building sign-in tools'
"$ROOT/scripts/build-signin-tools.sh"
if [[ ! -f "$shortcut" ]]; then
  # The dashboard's Install button hands off to the Launcher, a Wine service. Earlier steps
  # stop Wine, so start its services (wineboot) before sending anyone to the dashboard.
  installer_stage start 'starting the Launcher'
  wine wineboot > "$ROOT/logs/launcher-service.log" 2>&1
  watch_launcher_trust &
  trust_watcher=$!
  installer_stage start 'opening Chrome'
  dashboard_steps='1. Sign in to your SolidWorks Maker account if asked.
2. Click Install next to SOLIDWORKS Design.
3. If Chrome asks to allow access to the Launcher or devices on your network, click Allow.
4. If the SolidWorks installer does not open within a minute, click Install again.'
  open_browser
  if [[ "$installer_ui" == app ]]; then
    await_solidworks_app
  else
    installer_stage solidworks 'waiting for SolidWorks to install'
    installer_message "$install_text" 'Continue' 'Install SolidWorks' "$shortcut"
    # Continuing early asks again rather than failing.
    while [[ ! -f "$shortcut" ]]; do
      installer_message "SolidWorks isn't installed yet. Finish the installer, then click Continue.

$install_text" 'Continue' 'Install SolidWorks' "$shortcut"
    done
  fi
  kill "$trust_watcher" 2>/dev/null || true
  trust_watcher=''
fi
close_dashboard
# The initial graphics step prepares WebView2 before the vendor CAD files exist.
# Finish the CEF deployment only after the installer has closed, with Wine stopped.
installer_stage components 'waiting for the SolidWorks installer to close'
while [[ -n "$(installer_programs)" ]]; do sleep 2; done
wineserver -k
wineserver -w
installer_stage components 'finishing graphics support'
"$ROOT/scripts/install-dxmt.sh"
# Registering the CEF components starts Wine, and SOLIDWORKS' auto-start services (licensing,
# the Visualize queue) keep it running; the renderer step needs it stopped.
wineserver -k
wineserver -w
"$ROOT/scripts/install-intel-renderer.sh"
"$ROOT/scripts/install-named-app.sh"
installer_stage finish 'creating the Mac app'
python3 "$ROOT/scripts/tools/configure-shortcut.py" "$shortcut" "$SW_CONFIG_FILE"
"$ROOT/scripts/09-mac-launcher.sh"
if [[ "$installer_ui" == app ]]; then
  # Started apart from the window, so closing it leaves SOLIDWORKS running.
  installer_stage finish 'opening SolidWorks'
  "$ROOT/scripts/10-fresh-signin.sh" < /dev/null > "$ROOT/logs/first-launch.log" 2>&1 &!
  installer_emit finished 'SolidWorks is opening. Sign in to your SolidWorks Maker account in its window. This can take a minute.

Next time, open SolidWorks from Applications.'
  exit 0
fi
installer_message 'Setup is done. SolidWorks opens next: sign in to your SolidWorks Maker account in its window.

Next time, open SolidWorks from Applications.' 'Open SolidWorks'
print 'Setup is done. Next time, open SolidWorks from Applications.'
installer_stage finish 'opening SolidWorks'
"$ROOT/scripts/10-fresh-signin.sh"
