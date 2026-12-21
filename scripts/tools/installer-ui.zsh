# Guided-installer prompts. Source this from install-guided.sh.
# In a desktop session the installer opens its own window (InstallerApp.swift, compiled
# here with the Command Line Tools, so nothing is downloaded or needs signing) and runs
# inside it with SW_INSTALLER_UI=app. If the window can't be built, macOS's AppleScript
# dialogs are used; SW_INSTALLER_UI=terminal, or no desktop session, uses Terminal prompts.
# Values are passed to osascript as arguments, never pasted into AppleScript source.

SW_MAKERS_URL="${SW_MAKERS_URL:-https://www.solidworks.com/maker-cloud}"
installer_title='SolidWorks Maker'
installer_ui_dir="${${(%):-%x}:A:h}"
# Spotlight skips .noindex folders, so the window isn't listed as another SolidWorks app.
installer_window_app="${SW_TOOLS:-$ROOT/tools}/installer.noindex/SOLIDWORKS Maker Installer.app"
case "${SW_INSTALLER_UI:-auto}" in
  terminal|dialogs|app|window) installer_ui="$SW_INSTALLER_UI" ;;
  *)
    installer_ui=terminal
    if command -v osascript >/dev/null && [[ -z "${SSH_CONNECTION:-}" ]] \
       && [[ "$(launchctl managername 2>/dev/null || true)" == Aqua ]]; then
      installer_ui=window
    fi ;;
esac
installer_gui=0
[[ "$installer_ui" == (dialogs|window) ]] && installer_gui=1

# installer_open_window: build the installer window if needed and open it. Fails (so the
# caller falls back to dialogs) when it can't be built.
installer_open_window() {
  local src="$installer_ui_dir/InstallerApp.swift" app="$installer_window_app"
  local bin="$app/Contents/MacOS/SOLIDWORKS Maker Installer" log="$ROOT/logs/installer-window-build.log"
  # Earlier releases built it one folder up, where Spotlight found it.
  if [[ -d "${app:h:h}/${app:t}" && ! -e "$app" ]]; then
    mkdir -p "${app:h}"
    mv -- "${app:h:h}/${app:t}" "$app"
  fi
  if [[ ! -x "$bin" || "$src" -nt "$bin" ]]; then
    if ! xcrun --find swiftc >/dev/null 2>&1; then
      xcode-select --install 2>/dev/null || true
      print 'Complete the Command Line Tools installation in the macOS window.'
      read -r '?Press Return when installation has finished: '
      xcrun --find swiftc >/dev/null 2>&1 || return 1
    fi
    print 'Preparing the installer window…'
    rm -rf -- "$app"
    mkdir -p "$app/Contents/MacOS" "${log:h}"
    cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>SOLIDWORKS Maker Installer</string>
  <key>CFBundleIdentifier</key><string>io.github.lazy-jubei.solidworks-maker-installer</string>
  <key>CFBundleName</key><string>SOLIDWORKS Maker Installer</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
    if ! xcrun swiftc -Onone -parse-as-library -target "$(uname -m)-apple-macos13" -o "$bin" "$src" > "$log" 2>&1; then
      rm -rf -- "$app"
      print -u2 "The installer window could not be built (see $log); using dialogs instead."
      return 1
    fi
    # A signature that stays the same lets macOS remember its privacy answers across rebuilds.
    zsh "$installer_ui_dir/sign-app.zsh" "$app" || true
  fi
  # One window per install: bring an open one forward instead of starting another. Other
  # installs share the bundle identifier, so a new window still needs -n.
  if pgrep -qf -- "^$bin( |\$)"; then
    open "$app"
    return 0
  fi
  if [[ -n "${SW_UPDATE_SOURCE:-}" ]]; then
    # The downloaded sources are temporary: keep the bootstrap alive until this
    # window closes, and pass the source explicitly (LaunchServices drops env). However the
    # window ends (even force-quit), the choice was made there: never fall back to dialogs
    # and start an update nobody asked for.
    open -n -W "$app" --args --root "$ROOT" --update-source "$SW_UPDATE_SOURCE" ||
      print -u2 'The installer window closed unexpectedly. Run the install command again to continue.'
  else
    open -n "$app" --args --root "$ROOT"
  fi
}

# A preserving update is the default; reinstall still requires its own warning.
installer_existing_choice() {
  local choice
  if [[ "$installer_ui" == app ]]; then
    installer_emit existing
    choice="$(installer_app_read)"
  elif (( installer_gui )); then
    choice="$(installer_osascript 'on run argv
  set answer to display dialog "Existing setup files were found. Update keeps your SOLIDWORKS installation, settings and CAD files. Quit SolidWorks first." with title "SolidWorks setup files found" buttons {"Quit", "Reinstall or Uninstall…", "Update"} default button 3 cancel button 1
  if button returned of answer is "Update" then return "update"
  set other to display dialog "Reinstall deletes SolidWorks and installs everything again. Uninstall moves SolidWorks Maker to the Trash." with title "SolidWorks setup files found" buttons {"Cancel", "Uninstall…", "Reinstall…"} default button 1 cancel button 1
  if button returned of other is "Uninstall…" then return "uninstall"
  return "reinstall"
end run')"
  else
    print -u2 'SolidWorks setup files found. Update keeps any existing installation, settings and CAD files.'
    print -u2 'Quit SolidWorks first. Choose: update (default), reinstall, uninstall, or quit.'
    read -r 'choice?Choice [update]: '
    choice="${choice:-update}"
  fi
  # An update always includes Wine patches and browser graphics, so it can't leave them behind.
  case "$choice" in update|update-wine) print update-wine ;;
    reinstall) print reinstall ;;
    uninstall) print uninstall ;;
    quit|@@quit) exit 130 ;;
    *) print -u2 'Unknown update choice; nothing changed.'; return 2 ;;
  esac
}

# installer_uninstall <folder>: show what goes to the Trash, ask, then uninstall that
# installation with this release's uninstall.sh. Quit leaves everything in place.
installer_uninstall() {
  local target="$1" script="${installer_ui_dir:h}/uninstall.sh" list
  if [[ "$installer_ui" == app ]]; then installer_emit mode uninstall; fi
  if ! list="$(zsh "$script" --list "$target" 2>&1)"; then
    installer_message "$list

Choose the folder that contains install.sh and a scripts folder." 'Back' 'Not a SolidWorks Maker installation'
    return 1
  fi
  installer_message "Uninstalling moves these to the Trash, where you can still restore them until you empty it:

$list

This removes SOLIDWORKS, its settings and any files saved inside Wine (on its disk image). CAD files you saved on your Mac outside the disk image are kept.

Quit SolidWorks first. To keep everything, click Quit." 'Move to Trash' 'Uninstall SolidWorks Maker?'
  installer_stage finish 'uninstalling SolidWorks Maker'
  zsh "$script" "$target"
}

# installer_welcome <text>: the first page of a new install. When an earlier installation is
# found (find-installation.py: the default folder, the SolidWorks app, the folder earlier
# releases used, the mounted disk image), it also offers to uninstall that first; when only
# signs of one are found, Uninstall asks for its folder. Returns once Start is chosen.
installer_welcome() {
  local text="$1" found target how note reply done_note=''
  while true; do
    found=("${(@f)$(python3 "$installer_ui_dir/find-installation.py" --exclude "$ROOT" 2>/dev/null | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    data = {}
if data.get("found"):
    print(data["found"][0]["root"]); print(data["found"][0]["how"])
elif data.get("traces"):
    print("@@ask"); print(data["traces"][0]["how"])
else:
    print(); print()
')}")
    target="${found[1]:-}" how="${found[2]:-}"
    if [[ -z "$target" ]]; then
      installer_message "${done_note:+$done_note

}$text" 'Start' 'Welcome'
      return 0
    fi
    if [[ "$target" == @@ask ]]; then
      note="There are signs of an earlier SolidWorks Maker installation ($how), but its folder wasn't found. To remove it first, click Uninstall… and choose its folder."
    else
      note="An earlier SolidWorks Maker installation was found ($how):
$target
Click Uninstall… to remove it first, or Start to install alongside it."
    fi
    if [[ "$installer_ui" == app ]]; then
      installer_emit message 'Start' 'Welcome' "${done_note:+$done_note

}$text

$note" '' "$target"
      reply="$(installer_app_read)"
    elif (( installer_gui )); then
      reply="$(installer_osascript '
on run argv
  set answer to display dialog (item 1 of argv) with title (item 3 of argv) buttons {"Quit", "Uninstall…", "Start"} default button 3 cancel button 1 with icon note
  if button returned of answer is "Start" then return "ok"
  if item 2 of argv is not "@@ask" then return "@@uninstall " & (item 2 of argv)
  return "@@uninstall " & (POSIX path of (choose folder with prompt "Choose the SolidWorks Maker folder to uninstall"))
end run' "$text

$note" "$target" "$installer_title")"
    else
      print -r -- "$text"$'\n\n'"$note"
      read -r "reply?Type uninstall to remove it, or press Return to start: "
      if [[ "$reply" == uninstall ]]; then
        [[ "$target" != @@ask ]] || read -r "target?Folder to uninstall: "
        reply="@@uninstall ${(Q)target}"
      fi
    fi
    if [[ "$reply" != "@@uninstall "* ]]; then return 0; fi
    if installer_uninstall "${reply#@@uninstall }"; then
      done_note='The earlier installation was moved to the Trash.'
    else
      done_note='The uninstall did not finish. Details are in the Terminal panel.'
    fi
    if [[ "$installer_ui" == app ]]; then installer_emit mode install; fi
    installer_stage launcher 'checking for an earlier install'
  done
}

# App mode: messages to the window are tab-separated lines on stderr starting with @@sw
# (stdout is often captured by $(...)); answers come back one line at a time on stdin.
installer_emit() {
  local field out=()
  for field in "$@"; do
    field="${field//\\/\\\\}"
    field="${field//$'\t'/\\t}"
    out+=("${field//$'\n'/\\n}")
  done
  print -u2 -r -- "@@sw"$'\t'"${(pj:\t:)out}"
}

installer_app_read() {
  local reply
  IFS= read -r reply || reply='@@quit'
  if [[ "$reply" == '@@quit' ]]; then
    print -u2 'Setup cancelled.'
    exit 130
  fi
  print -r -- "$reply"
}

# installer_stage <step> <text>: record the current stage (named in failure messages).
# Steps: wine, launcher, components, solidworks, finish.
installer_stage() {
  stage="$2"
  if [[ "$installer_ui" == app ]]; then installer_emit stage "$1" "$2"; fi
}

# Run an AppleScript; "User canceled" (Quit or Escape) ends the installer cleanly.
installer_osascript() {
  local script="$1" result
  shift
  if ! result="$(osascript -e "$script" -- "$@" 2>&1)"; then
    if [[ "$result" == *'(-128)'* ]]; then
      print -u2 'Setup cancelled.'
      exit 130
    fi
    print -u2 -r -- "$result"
    return 1
  fi
  print -r -- "$result"
}

# installer_message <text> [button] [title] [file]: an information screen with one button (and
# Quit). With a file, the window keeps the button disabled until that file exists.
installer_message() {
  if [[ "$installer_ui" == app ]]; then
    installer_emit message "${2:-Continue}" "${3:-}" "$1" "${4:-}"
    installer_app_read >/dev/null
  elif (( installer_gui )); then
    installer_osascript '
on run argv
  display dialog (item 1 of argv) with title (item 3 of argv) buttons {"Quit", item 2 of argv} default button 2 cancel button 1 with icon note
end run' "$1" "${2:-Continue}" "$installer_title" >/dev/null
  else
    print -r -- "$1"
    read -r "?Press Return to continue: "
  fi
}

# installer_notify <text>: a passing status note while a long step runs.
installer_notify() {
  # The window shows the note itself; printing it too would repeat it under the progress bar.
  if [[ "$installer_ui" == app ]]; then
    installer_emit notify "$1"
    return
  fi
  print -r -- "$1"
  if (( installer_gui )); then
    installer_osascript 'on run argv
  display notification (item 1 of argv) with title (item 2 of argv)
end run' "$1" "$installer_title" >/dev/null || true
  fi
}

# installer_ask_dashboard [intro]: prints the URL to open in the Windows-identifying browser.
installer_ask_dashboard() {
  local text="${1:-Next, a Chrome window opens. Sign in to your SolidWorks Maker account there and download the 3DEXPERIENCE Launcher.}

Keep this address, or paste your own SolidWorks Maker dashboard address."
  local url
  if [[ "$installer_ui" == app ]]; then
    # The window explains the address field itself.
    installer_emit url "$SW_MAKERS_URL" "${1:-Click Open Chrome. In the Chrome window, sign in to your SolidWorks Maker account and download the 3DEXPERIENCE Launcher.}"
    url="$(installer_app_read)"
  elif (( installer_gui )); then
    url="$(installer_osascript '
on run argv
  set reply to display dialog (item 1 of argv) with title (item 3 of argv) default answer (item 2 of argv) buttons {"Quit", "Open Chrome"} default button 2 cancel button 1 with icon note
  return text returned of reply
end run' "$text" "$SW_MAKERS_URL" "$installer_title")"
  else
    print -u2 -r -- "$text"
    read -r "url?URL [$SW_MAKERS_URL]: "
  fi
  url="${${url##[[:space:]]#}%%[[:space:]]#}"
  [[ -n "$url" ]] || url="$SW_MAKERS_URL"
  [[ "$url" == https://* ]] || { print -u2 'Use an https:// address from your SolidWorks Maker account.'; return 1; }
  print -r -- "$url"
}

# installer_launcher_msi: prints the Launcher MSI to use. An existing copy wins,
# in order: the configured SW_LAUNCHER_MSI, Downloads, then the copy kept from a
# previous install. With no existing copy it prints the Chrome download
# location (Downloads) and returns 1, so the picker's field watches where a
# fresh download actually lands instead of a configured path that may never
# appear. Both the "already downloaded?" decision and the picker default use
# this, so they never disagree.
installer_launcher_msi() {
  if [[ -n "${SW_LAUNCHER_MSI:-}" && -f "$SW_LAUNCHER_MSI" ]]; then
    print -r -- "$SW_LAUNCHER_MSI"; return 0
  fi
  if [[ -f "$HOME/Downloads/3DEXPERIENCELauncher.msi" ]]; then
    print -r -- "$HOME/Downloads/3DEXPERIENCELauncher.msi"; return 0
  fi
  if [[ -f "$CACHE/installers/3DEXPERIENCELauncher.msi" ]]; then
    print -r -- "$CACHE/installers/3DEXPERIENCELauncher.msi"; return 0
  fi
  print -r -- "$HOME/Downloads/3DEXPERIENCELauncher.msi"
  return 1
}

# installer_choose_msi [found]: prints the path of the downloaded Launcher MSI. The field starts
# at the browser's usual download location; Browse… opens a file picker in Downloads. With
# "found", the Launcher was already downloaded and no Chrome window was opened for it.
installer_choose_msi() {
  local default
  default="$(installer_launcher_msi || true)"
  local text='In the Chrome window, sign in to your SolidWorks Maker account and download the 3DEXPERIENCE Launcher.

When the download is done, click Continue.' browser=browser
  if [[ "${1:-}" == found ]]; then
    text='Found the 3DEXPERIENCE Launcher you downloaded earlier. Click Continue to use it.'
    browser=''
  fi
  local msi
  if [[ "$installer_ui" == app ]]; then
    installer_emit msi "$default" "$text" "$browser"
    # Relaunch Chrome answers with @@relaunch; keep waiting for the file after it.
    while true; do
      msi="$(installer_app_read)"
      [[ "$msi" == @@relaunch ]] || break
      if (( $+functions[installer_reopen_browser] )); then installer_reopen_browser; fi
    done
  elif (( installer_gui )); then
    # Loops until the path names an existing file, so an unfinished download is not an error.
    msi="$(installer_osascript '
on run argv
  set intro to item 1 of argv
  set chosen to item 2 of argv
  set prompt to intro
  repeat
    set reply to display dialog prompt with title (item 3 of argv) default answer chosen buttons {"Quit", "Browse…", "Continue"} default button 3 cancel button 1 with icon note
    set chosen to text returned of reply
    if button returned of reply is "Browse…" then
      try
        set chosen to POSIX path of (choose file with prompt "Select the 3DEXPERIENCE Launcher installer (.msi)" default location (path to downloads folder))
      end try
      set prompt to intro
    else
      try
        set found to (POSIX file chosen) as alias
        return chosen
      on error
        set prompt to "No file was found at this path yet. Wait for the download to finish, or click Browse… to find it." & return & return & intro
      end try
    end if
  end repeat
end run' "$text" "$default" "$installer_title")"
  else
    print -u2 -r -- "$text"
    read -r "msi?Launcher MSI path [$default]: "
    msi="${(Q)msi}"
    [[ -n "$msi" ]] || msi="$default"
  fi
  [[ -f "$msi" && "${msi:e:l}" == msi ]] || { print -u2 "That is not an .msi file: $msi"; return 1; }
  print -r -- "$msi"
}

# installer_failed <stage>: tell the user in a dialog when a step stops the installer.
installer_failed() {
  print -u2 -r -- "Setup stopped while $1"
  if [[ "$installer_ui" == app ]]; then
    installer_emit failed "$1"
  elif (( installer_gui )); then
    installer_osascript '
on run argv
  display alert (item 1 of argv) message (item 2 of argv) as critical buttons {"OK"} default button 1
end run' "Setup stopped while $1" 'Details are in the Terminal window. Fix the problem, then run the same command again.' >/dev/null || true
  fi
}
