#!/bin/zsh
# Uninstall a SolidWorks Maker installation by moving it to the Trash, so it can still be
# restored from there. Nothing is deleted outright.
#   uninstall.sh --list <installation folder>   print what would be moved, one item per line
#   uninstall.sh <installation folder>          eject its disk image and move the items
# Moved: the SolidWorks apps in ~/Applications built from this installation, its Wine disk
# image (SOLIDWORKS, its settings, and any files saved inside Wine), the installation folder
# and the tools built for it. Kept: CAD files saved on the Mac outside the disk image, and
# what other installations share (Wine runtimes, toolchains, logs).
set -eu
mode=uninstall
if [[ $# == 2 && $1 == --list ]]; then mode=list; shift; fi
[[ $# == 1 && $1 != -* ]] || { print -u2 'Usage: uninstall.sh [--list] <installation folder>'; exit 2; }
root="${1:A}"
here="${0:A:h}"
[[ -d "$root" && ! -L "$1" && -f "$root/scripts/env.sh" && ! -e "$root/.git" ]] || {
  print -u2 "Not a SolidWorks Maker installation folder: $1"; exit 1
}
# Read that installation's own settings (its image, mount point, local tools), not the caller's.
unset SW_IMAGE SW_VOL SW_PREFIX SW_TOOLS SW_BUILD SW_CONFIG_FILE SW_LOCAL_SUPPORT SW_PREPARE_LOCAL_WINE
export SW_PROJECT_ROOT="$root"
source "$root/scripts/env.sh"
support="${${SW_LOCAL_SUPPORT:-$HOME/Library/Application Support/SolidWorksWine}:A}"
SW_TOOLS="${SW_TOOLS:-}"

items=("${(@f)$(python3 "$here/tools/find-installation.py" --apps "$root")}")
items=(${items:#})
inside() { [[ "${1:A}" == "$root" || "${1:A}" == "$root"/* ]]; }
if [[ -e "$IMAGE" ]] && ! inside "$IMAGE"; then items+=("${IMAGE:A}"); fi
if [[ "$root" == "$support" ]]; then
  # Earlier releases installed into the folder every installation shares for Wine runtimes and
  # tools: move this installation's own files, keep the shared *.noindex folders.
  setopt local_options extended_glob
  items+=("$root"/*(DN^/) "$root"/^*.noindex(DN/))
else
  items+=("$root")
  if [[ -n "$SW_TOOLS" && -d "$SW_TOOLS" ]] && ! inside "$SW_TOOLS"; then items+=("${SW_TOOLS:A}"); fi
fi

if [[ $mode == list ]]; then
  print -rl -- $items
  exit 0
fi

# The image has to be ejected first. Never forced: if SOLIDWORKS or Wine still has files open
# on it, stop here and change nothing.
mounted="$(python3 "$here/tools/find-installation.py" --mounted "$VOL" 2>/dev/null || true)"
if [[ -n "$mounted" && "${mounted:A}" == "${IMAGE:A}" ]]; then
  print -r -- "Ejecting $VOL…"
  if ! hdiutil detach "$VOL" > /dev/null; then
    print -u2 'The SolidWorks disk image is in use. Quit SolidWorks and Wine, then try again. Nothing was moved.'
    exit 1
  fi
fi

# SW_TRASH_COMMAND: for tests only, a stand-in for macOS's trash command.
trash_command="${SW_TRASH_COMMAND:-/usr/bin/trash}"
to_trash() {
  if [[ -x "$trash_command" ]]; then
    # No "--": macOS's trash takes every argument as a file, "--" included. Items are absolute
    # paths, so none starts with "-".
    "$trash_command" "$1"
  else
    # macOS before 15 has no trash command; Finder can do it (macOS may ask to allow that once).
    osascript -e 'on run argv
  tell application "Finder" to delete (POSIX file (item 1 of argv) as alias)
end run' -- "$1" > /dev/null
  fi
}
failed=()
for item in $items; do
  [[ -e "$item" || -L "$item" ]] || continue
  print -r -- "Moving to the Trash: $item"
  to_trash "$item" || failed+=("$item")
done
if (( ${#failed} )); then
  print -u2 'These could not be moved to the Trash (a network share has no Trash). Delete them yourself if you no longer need them:'
  print -u2 -rl -- $failed
  exit 1
fi
print 'SolidWorks Maker was uninstalled. Everything removed is in the Trash until you empty it.'
