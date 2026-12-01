#!/bin/zsh
# Give SolidWorks its own name and icon in the Dock and Activity Monitor (instead of "wine").
set -eu
source "${0:A:h}/env.sh"
python3 "$ROOT/scripts/tools/require-stopped.py" "$WINE_APP/Contents/Resources/wine/bin/wineserver"
# Only the name is at stake, so a failure must not stop an install or update.
python3 "$ROOT/scripts/tools/named-app.py" install "$WINE_APP" "$WINEPREFIX" ||
  print -u2 'Could not give SolidWorks its own Dock name; it will still appear as "wine".'
