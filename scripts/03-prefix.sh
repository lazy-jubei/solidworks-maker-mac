#!/bin/zsh
# Install the runtime dependencies into a new prefix. Winetricks skips verbs it has already
# recorded, but re-running hangs in `wineserver -w` once the Launcher service is installed.
# Verbs come from community reports of SolidWorks under Wine (dotnet48, vcrun,
# win10); see notes in README.md.
# Two lanes run at once: the fonts (plain files and registry entries) beside the installers,
# which use Windows Installer and so must run one after another. win11 runs last because the
# .NET installer changes the Windows version.
set -eu
source "${0:A:h}/env.sh"
LOG="$ROOT/logs"; mkdir -p "$LOG" "$W_CACHE" "$XDG_CACHE_HOME"
run_verb() {
  local verb="$1" verb_result
  echo "=== $verb $(date +%T)"
  if winetricks -q --force "$verb" > "$LOG/winetricks-$verb.log" 2>&1; then
    echo "=== $verb rc=0 $(date +%T)"
  else
    verb_result=$?
    print -u2 "Dependency $verb failed; see $LOG/winetricks-$verb.log"
    return "$verb_result"
  fi
}

install_dotnet() {
  local dotnet_status archive release full_key wow64_key
  if run_verb dotnet48; then
    return
  else
    dotnet_status=$?
  fi
  # Some fresh WoW64 prefixes unpack .NET 4.0 without installing it. Winetricks
  # has already downloaded the full 4.8 installer, which can install directly.
  grep -Fq 'warning: dotnet40 install completed, but installed file' "$LOG/winetricks-dotnet48.log" ||
    return "$dotnet_status"
  archive="$W_CACHE/dotnet48/ndp48-x86-x64-allos-enu.exe"
  [[ -f "$archive" ]] || return "$dotnet_status"
  printf '%s  %s\n' 95889d6de3f2070c07790ad6cf2000d33d9a1bdfc6a381725ab82ab1c314fd53 "$archive" |
    shasum -a 256 -c -
  full_key='HKLM\Software\Microsoft\NET Framework Setup\NDP\v4\Full'
  wow64_key='HKLM\Software\WOW6432Node\Microsoft\NET Framework Setup\NDP\v4\Full'
  wine reg delete 'HKCU\Software\Wine\DllOverrides' /v mscoree /f >/dev/null 2>&1 || true
  wine reg delete "$full_key" /v Install /f >/dev/null 2>&1 || true
  wine reg delete "$wow64_key" /v Install /f >/dev/null 2>&1 || true
  wine winecfg -v win7
  WINEDLLOVERRIDES='fusion=b' wine "$archive" /sfxlang:1027 /q /norestart > "$LOG/dotnet48-direct.log" 2>&1
  wineserver -w
  release="$(wine reg query "$full_key" /v Release | tr -d '\r' | awk '$1 == "Release" && $2 == "REG_DWORD" {print $3}')"
  if [[ ! "$release" =~ '^0x[0-9a-fA-F]+$' ]] || (( release < 528040 )) ||
     [[ ! -f "$WINEPREFIX/drive_c/windows/Microsoft.NET/Framework64/v4.0.30319/ngen.exe" ]]; then
    print -u2 'The .NET 4.8 installer did not register a complete runtime. See logs/dotnet48-direct.log.'
    return 1
  fi
  # A direct 4.8 install expects Windows to provide the CLR loader (mscoree.dll). Wine's builtin
  # one can't start this runtime (csc fails with CS0007), so take Microsoft's from .NET 4.0.
  install_clr_loader
  wine reg add 'HKCU\Software\Wine\DllOverrides' /v mscoree /t REG_SZ /d native,builtin /f
  if ! wine 'C:\windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe' /nologo /help > "$LOG/dotnet48-csc.log" 2>&1; then
    print -u2 'The .NET compiler cannot start after the .NET 4.8 install. See logs/dotnet48-csc.log.'
    return 1
  fi
}

install_clr_loader() {
  local archive="$W_CACHE/dotnet40/dotNetFx40_Full_x86_x64.exe" unpack
  [[ -f "$archive" ]] || { print -u2 "Missing $archive (winetricks dotnet40 download)"; return 1; }
  printf '%s  %s\n' 65e064258f2e418816b304f646ff9e87af101e4c9552ab064bb74d281c38659f "$archive" |
    shasum -a 256 -c -
  # The package is a Windows self-extractor; its netfx_Core cabinet holds both loaders.
  unpack="$(mktemp -d "$WINEPREFIX/drive_c/dotnet40-unpack.XXXXXX")"
  {
    wine "$archive" "/x:C:\\${unpack:t}" /q > "$LOG/dotnet40-unpack.log" 2>&1
    wineserver -w
    cabextract -q -d "$unpack/loader" -F '_003_mscoree_dll_*' "$unpack/netfx_Core.mzz" 2>/dev/null
    for file folder in amd64 system32 x86 syswow64; do
      [[ -f "$unpack/loader/_003_mscoree_dll_$file" ]] || { print -u2 'No CLR loader in the .NET 4.0 package.'; return 1; }
      cp "$unpack/loader/_003_mscoree_dll_$file" "$WINEPREFIX/drive_c/windows/$folder/mscoree.dll.new"
      mv "$WINEPREFIX/drive_c/windows/$folder/mscoree.dll.new" "$WINEPREFIX/drive_c/windows/$folder/mscoree.dll"
    done
  } always {
    /bin/rm -rf -- "$unpack"
  }
}

# Create the prefix once, so the lanes don't both initialise it.
echo "=== create prefix $(date +%T)"
wine wineboot -i > "$LOG/prefix-create.log" 2>&1
wineserver -w
fonts_pid=''
trap 'rc=$?; if [[ -n "$fonts_pid" ]]; then kill "$fonts_pid" 2>/dev/null || true; fi; exit $rc' EXIT
run_verb corefonts &
fonts_pid=$!
run_verb vcrun2022
install_dotnet
run_verb msxml6
wait "$fonts_pid" || exit $?
fonts_pid=''
wineserver -w
run_verb win11
wineserver -w
# The installer checks these VC11 DLLs' versions and ships real copies. Wine has builtins of the
# same names that are preferred by default and carry no version resource.
for dll in msvcr110 msvcp110 atl110 vcomp110 vccorlib110; do
  wine reg add 'HKCU\Software\Wine\DllOverrides' /v "$dll" /t REG_SZ /d native,builtin /f > /dev/null 2>&1
done
if [[ -f "$WINEPREFIX/winetricks.log" ]]; then cat "$WINEPREFIX/winetricks.log"; fi
wine cmd /c ver
df -h / "$VOL"
