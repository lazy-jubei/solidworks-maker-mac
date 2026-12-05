#!/bin/zsh
# Exits 0 when the configured disk image holds a complete SOLIDWORKS installation (the same test
# scripts/update-wine.sh makes), mounting the image if needed. Prints nothing.
set -eu
source "${0:A:h}/env.sh"
"${0:A:h}/01-storage.sh" --existing > /dev/null 2>&1 || exit 1
cad="$WINEPREFIX/drive_c/Program Files/Dassault Systemes/SOLIDWORKS 3DEXPERIENCE R2026x/SOLIDWORKS"
[[ -f "$WINEPREFIX/system.reg" \
   && -f "$WINEPREFIX/drive_c/users/Public/Desktop/SOLIDWORKS Design.lnk" \
   && -f "$cad/sldworks.exe" ]]
