# Shared settings. Source this: `source scripts/env.sh`
# Resolve relative to this checkout, including when sourced from another directory.
ROOT="${SW_PROJECT_ROOT:-${${(%):-%x}:A:h:h}}"
SW_CONFIG_FILE="${SW_CONFIG_FILE:-$ROOT/config.local.zsh}"
if [[ -f "$SW_CONFIG_FILE" ]]; then source "$SW_CONFIG_FILE"; fi
CACHE="$ROOT/cache"                       # downloads, on the share
IMAGE="${SW_IMAGE:-$ROOT/swwine.sparsebundle}"  # holds Wine + prefix, on the share
IMAGE_SIZE="200g"
VOL="${SW_VOL:-/Volumes/SWWine}"
SW_LOCAL_SUPPORT="${SW_LOCAL_SUPPORT:-$HOME/Library/Application Support/SolidWorksWine}"
# Tools built for this project (the installer window, sign-in helpers).
sw_project_key="$(print -rn -- "${ROOT:A}" | /usr/bin/shasum -a 256)"
export SW_TOOLS="${SW_TOOLS:-$SW_LOCAL_SUPPORT/tools.noindex/${sw_project_key%% *}}"

# 11.16 because scripts/patches/ are byte-exact binary patches for this build. Stock
# 11.21 hung forever compiling 32-bit .NET under Rosetta.
WINE_VERSION="11.16"
WINE_FLAVOR="staging"
WINE_URL="https://github.com/Gcenx/macOS_Wine_builds/releases/download/$WINE_VERSION/wine-$WINE_FLAVOR-$WINE_VERSION-macos-x64.tar.xz"
WINETRICKS_VERSION="20260125"
WINETRICKS_URL="https://raw.githubusercontent.com/Winetricks/winetricks/$WINETRICKS_VERSION/src/winetricks"

# Detect physical Apple Silicon even when the shell itself runs under Rosetta.
SW_HOST_ARM64=0
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || true)" == 1 ]]; then
  SW_HOST_ARM64=1
fi

export WINEARCH=win64
export WINEPREFIX="${SW_PREFIX:-$VOL/prefix-$WINE_VERSION}"
# Native compilers and generated build tools need to execute from the Mac's local disk.
sw_prefix_key="$(print -rn -- "${WINEPREFIX:A}" | /usr/bin/shasum -a 256)"
SW_BUILD_DIR="${SW_BUILD:-$SW_LOCAL_SUPPORT/build.noindex/${sw_prefix_key%% *}}"
sw_prefix_key="${sw_prefix_key%% *}"
sw_runtime_root="$SW_LOCAL_SUPPORT/runtime.noindex"
sw_runtime_version="wine-$WINE_FLAVOR-$WINE_VERSION"
# Wine's initial INF setup truncates its command line at MAX_PATH.
SW_LOCAL_WINE_DIR="$sw_runtime_root/${sw_prefix_key[1,24]}/$sw_runtime_version"
if [[ -f "$sw_runtime_root/$sw_prefix_key/$sw_runtime_version/.ready" ]]; then
  SW_LOCAL_WINE_DIR="$sw_runtime_root/$sw_prefix_key/$sw_runtime_version"
fi
SW_LEGACY_WINE_APP="$VOL/wine-$WINE_FLAVOR-$WINE_VERSION/Wine Staging.app"
if [[ "${SW_PREPARE_LOCAL_WINE:-0}" == 1 || -f "$SW_LOCAL_WINE_DIR/.ready" ]]; then
  export WINE_APP="$SW_LOCAL_WINE_DIR/Wine Staging.app"
else
  export WINE_APP="$SW_LEGACY_WINE_APP"
fi
if [[ "$WINE_APP" == "$SW_LEGACY_WINE_APP" ]]; then
  SW_WINE_BIN="$VOL/bin"
else
  SW_WINE_BIN="$SW_LOCAL_WINE_DIR/bin"
fi
export W_CACHE="$CACHE/winetricks"        # winetricks must not fill the local disk
export XDG_CACHE_HOME="$CACHE/xdg"
if [[ -d "$VOL/tmp" ]]; then
  export TMPDIR="$VOL/tmp"
else
  export TMPDIR=/private/tmp
fi
export PATH="$WINE_APP/Contents/Resources/wine/bin:$SW_WINE_BIN:/opt/local/bin:$PATH:$SW_TOOLS/bin"
export WINEDEBUG="${WINEDEBUG:--all}"

# PATH for Wine source builds: $1 (llvm-mingw) first, then MacPorts' bison 3 (macOS's own
# bison is too old), installed by check-setup-requirements.sh.
sw_build_path() {
  print -r -- "$1:/opt/local/bin:/usr/bin:/bin:$SW_TOOLS/bin"
}

sw_mingw_bin() {
  python3 "$ROOT/scripts/tools/setup-llvm-mingw.py" "$CACHE" "$SW_LOCAL_SUPPORT/toolchains.noindex"
}

# Run the toolchain natively even though the build produces x86 Wine modules.
sw_native_build() {
  if (( SW_HOST_ARM64 )); then
    arch -arm64 "$@"
  else
    "$@"
  fi
}

# sw_cad_release: prints the folder name of the installed SOLIDWORKS release, such as
# "SOLIDWORKS 3DEXPERIENCE R2027x" (the newest one if there are several). The installer picks
# the release, so it isn't fixed here. Fails when none is installed.
sw_cad_release() {
  emulate -L zsh
  local dir
  for dir in "$WINEPREFIX/drive_c/Program Files/Dassault Systemes/SOLIDWORKS 3DEXPERIENCE R"<->x(N/On); do
    if [[ -f "$dir/SOLIDWORKS/sldworks.exe" ]]; then print -r -- "${dir:t}"; return 0; fi
  done
  return 1
}
