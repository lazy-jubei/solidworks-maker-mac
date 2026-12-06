#!/bin/zsh
# Apply this release's supported Wine patches and browser graphics in place.
# Never invoke setup.sh, prefix initialization or the guided reinstall here.
set -eu
unset SW_BUILD_ONLY
(( $# == 0 )) || { print -u2 'Usage: scripts/update-wine.sh'; exit 2; }
source "${0:A:h}/env.sh"
lock="$ROOT/.sw-update-lock"
mkdir "$lock" 2>/dev/null || { print -u2 'Another update is running (or left .sw-update-lock after interruption).'; exit 1; }
# Quitting the installer window sends TERM; exit through the EXIT trap so the lock goes too.
trap 'set +e; exit 143' TERM HUP INT
# candidate: a config.local.zsh being tried (see adopt_image); removed on any exit.
candidate=''
trap '[[ -z "$candidate" ]] || rm -f -- "$candidate"; rmdir "$lock"' EXIT
storage="$ROOT/scripts/01-storage.sh"
valid_installation() {
  [[ -f "$WINEPREFIX/system.reg" \
     && -f "$WINEPREFIX/drive_c/users/Public/Desktop/SOLIDWORKS Design.lnk" ]] && sw_cad_release > /dev/null
}
# adopt_image <image> <mount point> [prefix folder name]: switch config.local.zsh to an existing
# disk image when it holds a complete installation. Changes nothing and fails otherwise.
adopt_image() {
  local image="$1" volume="$2" prefix="${3:-}" config="$SW_CONFIG_FILE"
  candidate="$(mktemp "${config:h}/.sw-image-config.XXXXXXXX")"
  [[ ! -f "$config" ]] || cat "$config" > "$candidate"
  printf '\nexport SW_IMAGE=%q\nexport SW_VOL=%q\n' "$image" "$volume" >> "$candidate"
  if [[ -n "$prefix" ]]; then
    printf 'export SW_PREFIX=%q\n' "$volume/$prefix" >> "$candidate"
  else
    print 'unset SW_PREFIX' >> "$candidate"
  fi
  # Check in a subshell, so a rejected candidate leaves this shell's settings as they were.
  if ! (trap - EXIT; export SW_CONFIG_FILE="$candidate"; source "$ROOT/scripts/env.sh"; "$storage" --existing && valid_installation); then
    rm -f -- "$candidate"; candidate=''
    return 1
  fi
  # The adopted prefix's own shortcut has the account's tenant and registry.
  (trap - EXIT; export SW_CONFIG_FILE="$candidate"; source "$ROOT/scripts/env.sh"
   python3 "$ROOT/scripts/tools/configure-shortcut.py" \
     "$WINEPREFIX/drive_c/users/Public/Desktop/SOLIDWORKS Design.lnk" "$candidate") \
    || { rm -f -- "$candidate"; candidate=''; return 1; }
  mv -- "$candidate" "$config"; candidate=''
  source "$ROOT/scripts/env.sh"
}
# installed_prefixes <mount point>: sets $found to the folder names of the complete
# installations on a mounted image. (No subshells: they would run the lock's EXIT trap.)
installed_prefixes() {
  local dir saved="$WINEPREFIX"
  found=()
  for dir in "$1"/prefix-*(N/); do
    WINEPREFIX="$dir"
    if valid_installation; then found+=("${dir:t}"); fi
  done
  WINEPREFIX="$saved"
}
installed=1
"$storage" --existing && valid_installation || installed=0
if (( ! installed )); then
  # A new install folder (or a reset config.local.zsh) still points at its own, missing image
  # while the earlier installation's image is mounted at the same place. Use that one.
  mounted="$(python3 "$ROOT/scripts/tools/image-mount-state.py" --backing "$VOL" 2>/dev/null || true)"
  if [[ -n "$mounted" && -d "$mounted" && "${mounted:A}" != "${IMAGE:A}" ]]; then
    installed_prefixes "$VOL"
    default="prefix-$WINE_VERSION"
    # The standard prefix wins; otherwise only an unambiguous single installation is adopted.
    if (( ${found[(Ie)$default]} )); then
      adopt_image "$mounted" "$VOL" && installed=1
    elif (( ${#found} == 1 )); then
      adopt_image "$mounted" "$VOL" "$found[1]" && installed=1
    fi
    (( ! installed )) || print -r -- "Using the SOLIDWORKS installation in $mounted ($WINEPREFIX); saved to $SW_CONFIG_FILE."
  fi
fi
if (( ! installed )); then
  print -u2 -- "No complete SOLIDWORKS installation was found in $IMAGE."
  print -u2 -- "Expected SOLIDWORKS and its Wine registry in $WINEPREFIX."
  print -u2 -- "If you moved the installation, check SW_IMAGE, SW_VOL and SW_PREFIX in $SW_CONFIG_FILE."
  [[ "${SW_INSTALLER_UI:-}" == app ]] || exit 1
  source "$ROOT/scripts/tools/installer-ui.zsh"
  installer_emit missing-installation "$IMAGE"
  selected="$(installer_app_read)"
  if [[ "$selected" == '@@reinstall' ]]; then
    installer_message 'Reinstalling replaces the configured Wine prefix and deletes any files saved inside it. Back up those files before continuing.' 'Delete and Reinstall' 'Reinstall SolidWorks?'
    exit 20
  fi
  [[ "$selected" == /*.sparsebundle && -d "$selected" && -f "$selected/Info.plist" ]] || {
    print -u2 'Select an existing SOLIDWORKS sparsebundle disk image.'
    exit 1
  }
  # Leave any other image mounted. The new mount path also keeps the two
  # prefixes distinct while this candidate is being checked.
  recovery_volume="${VOL}-Recovered"
  while [[ -e "$recovery_volume" || -L "$recovery_volume" ]]; do
    recovery_volume+="X"
  done
  if ! adopt_image "$selected" "$recovery_volume"; then
    print -u2 -- "The selected image does not contain a SOLIDWORKS installation in $recovery_volume/prefix-$WINE_VERSION."
    # Only detach the alternate mount created for this selection.
    [[ ! -d "$recovery_volume" ]] || hdiutil detach "$recovery_volume" || true
    exit 1
  fi
fi
legacy_server="$SW_LEGACY_WINE_APP/Contents/Resources/wine/bin/wineserver"
server="$SW_LOCAL_WINE_DIR/Wine Staging.app/Contents/Resources/wine/bin/wineserver"
python3 "$ROOT/scripts/tools/require-stopped.py" "$legacy_server" "$server"
export SW_PREPARE_LOCAL_WINE=1
source "${0:A:h}/env.sh"
mkdir -p "$ROOT/logs"
# Build and patch the local runtime before making it the launch default.
"$ROOT/scripts/tools/check-setup-requirements.sh"
for stage in 02-wine.sh build-shell32.sh install-ntdll-shim.sh build-mac-gdi.sh build-button-capture.sh; do
  python3 "$ROOT/scripts/tools/require-stopped.py" "$legacy_server" "$server"
  "$ROOT/scripts/$stage"
done
# Registry commands start background Wine services. Stop them before DLL deployment,
# and on failure, rather than leaving half-finished update processes running.
trap 'WINEPREFIX="$WINEPREFIX" "$server" -k 2>/dev/null || true; WINEPREFIX="$WINEPREFIX" "$server" -w 2>/dev/null || true; rmdir "$lock"' EXIT
"$ROOT/scripts/install-windows-fonts.sh"
"$ROOT/scripts/build-signin-tools.sh"
"$server" -k
"$server" -w
"$ROOT/scripts/install-dxmt.sh"
"$ROOT/scripts/06-settings.sh"
"$server" -k
"$server" -w
"$ROOT/scripts/install-intel-renderer.sh"
"$ROOT/scripts/install-named-app.sh"
# An update can replace one half of a patched module and silently turn a fix off.
python3 "$ROOT/scripts/check-installed-modules.py"
touch "$SW_LOCAL_WINE_DIR/.ready"
"$ROOT/scripts/09-mac-launcher.sh"
print 'Wine patches and browser graphics updated. Open SolidWorks from Applications.'
