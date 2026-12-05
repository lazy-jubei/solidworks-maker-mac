#!/bin/zsh
# Download and unpack the pinned Wine build and winetricks; verify they run.
set -eu
source "${0:A:h}/env.sh"
python3 "${0:A:h}/tools/require-stopped.py" "$WINE_APP/Contents/Resources/wine/bin/wineserver"
if [[ ! -x "$WINE_APP/Contents/Resources/wine/bin/wine" ]]; then
  # Keep using the old cache filename. Gcenx renamed the upstream asset
  # without changing its contents.
  TAR="$CACHE/wine-$WINE_FLAVOR-$WINE_VERSION-osx64.tar.xz"
  verify_archive() {
    printf '%s  %s\n' cd68f230c773a761b8a0423a08c51fbe49e89b6e52246f3866898d259a4988c6 "$1" | shasum -a 256 -c -
  }
  if [[ ! -f "$TAR" ]] || ! verify_archive "$TAR"; then
    mkdir -p "$CACHE"
    download="$(mktemp "$TAR.part.XXXXXXXX")"
    trap '/bin/rm -f -- "$download"' EXIT
    curl --proto '=https' -fL --retry 3 -o "$download" "$WINE_URL"
    verify_archive "$download"
    mv "$download" "$TAR"
    trap - EXIT
  fi
  mkdir -p "${WINE_APP:h}"
  staging="$(mktemp -d "${WINE_APP:h}/unpack.XXXXXXXX")"
  trap '[[ -z "${staging:-}" ]] || /bin/rm -rf -- "$staging"' EXIT
  tar -xJf "$TAR" -C "$staging"
  [[ -x "$staging/Wine Staging.app/Contents/Resources/wine/bin/wine" ]]
  if [[ -e "$WINE_APP" ]]; then
    mv "$WINE_APP" "$staging/previous"
  fi
  if ! mv "$staging/Wine Staging.app" "$WINE_APP"; then
    [[ ! -e "$staging/previous" ]] || mv "$staging/previous" "$WINE_APP"
    exit 1
  fi
  /bin/rm -rf -- "$staging"
  trap - EXIT
fi
ls "${WINE_APP:h}"
# Rosetta 32<->64-bit mode-switch fix and wineserver crash fix, from the altium-wine kit
# (LGPL 2.1+, github.com/lazy-jubei/altium-wine). Originals are kept as *.stock.
RES="$WINE_APP/Contents/Resources/wine"
CPU="$RES/lib/wine/x86_64-windows/wow64cpu.dll"
if [[ "$SW_HOST_ARM64" == 1 && ! -f "$CPU.stock" ]]; then
  cp "$CPU" "$CPU.stock"
  python3 -I "${0:A:h}/patches/wow64cpu-rosetta-trampoline.py" "$CPU.stock" "$CPU"
fi
if [[ ! -f "$RES/bin/wineserver.stock" ]]; then
  cp "$RES/bin/wineserver" "$RES/bin/wineserver.stock"
  python3 -I "${0:A:h}/patches/wineserver-wakeup-epipe.py" "$RES/bin/wineserver.stock" "$RES/bin/wineserver"
  codesign -s - -f "$RES/bin/wineserver"
fi

# Keep the Staging protocol and stop enumeration of unlinked windows on teardown.
server_candidate="$(mktemp "$RES/bin/wineserver.XXXXXXXX")"
trap '/bin/rm -- "$server_candidate"' EXIT
python3 -I "${0:A:h}/patches/wineserver-window-list.py" "$RES/bin/wineserver" "$server_candidate"
if ! cmp -s "$RES/bin/wineserver" "$server_candidate"; then
  codesign -s - -f "$server_candidate"
  codesign --verify --strict "$server_candidate"
  mv -f "$server_candidate" "$RES/bin/wineserver"
else
  /bin/rm -- "$server_candidate"
fi
trap - EXIT
if [[ ! -x "$SW_WINE_BIN/winetricks" ]]; then
  mkdir -p "$SW_WINE_BIN"
  curl --proto '=https' -fL --retry 3 -o "$SW_WINE_BIN/winetricks.part" "$WINETRICKS_URL"
  chmod +x "$SW_WINE_BIN/winetricks.part"
  mv "$SW_WINE_BIN/winetricks.part" "$SW_WINE_BIN/winetricks"
fi
wine --version
winetricks --version
