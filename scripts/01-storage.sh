#!/bin/zsh
# Create (first run) and mount the case-insensitive HFS+ image on the share.
set -eu
case "${1:-}" in
  '') ;;
  --existing) ;;
  *) print -u2 'Usage: 01-storage.sh [--existing]'; exit 2 ;;
esac
source "${0:A:h}/env.sh"
if [[ "${1:-}" == --existing && ! -d "$IMAGE" ]]; then
  print -u2 -- "No existing Wine image at $IMAGE. Set SW_IMAGE in $SW_CONFIG_FILE to the image that contains your installation."
  exit 1
fi
# Another SolidWorks setup's image (an earlier install folder, a moved image) may be mounted
# here. It is never ejected for this one: say whose it is and how to go on.
foreign="$(python3 "${0:A:h}/tools/image-mount-state.py" --backing "$VOL")"
if [[ -n "$foreign" && "${foreign:A}" != "${IMAGE:A}" ]]; then
  print -u2 -- "Another SolidWorks disk image is mounted at $VOL: $foreign"
  print -u2 -- "To use the SolidWorks installed on it, add this line to $SW_CONFIG_FILE:"
  print -u2 -- "export SW_IMAGE=${(qq)foreign}"
  print -u2 -- "To set up separately, quit the SolidWorks that uses it, eject $VOL, then try again."
  exit 1
fi
mount_state="$(python3 "${0:A:h}/tools/image-mount-state.py" "$IMAGE" "$VOL")"
mkdir -p "$CACHE"
if [[ "${1:-}" != --existing && "$mount_state" == unmounted && ! -d "$IMAGE" ]]; then
  # hdiutil create fails directly on SMB ("RPC version wrong"); an empty image is
  # only ~30 MB, so create it locally and move it to the share.
  tmpd="$(mktemp -d /private/tmp/swwine.XXXXXX)"
  # HFS+, not APFS: an APFS image on this share starts failing every file create
  # with "Operation not supported" shortly after mounting.
  hdiutil create -size "$IMAGE_SIZE" -type SPARSEBUNDLE -fs HFS+ -volname "${VOL:t}" "$tmpd/${IMAGE:t}"
  mv "$tmpd/${IMAGE:t}" "$IMAGE"
  rmdir "$tmpd"
fi
if [[ "$mount_state" == unmounted ]]; then
  hdiutil attach "$IMAGE" -mountpoint "$VOL" -nobrowse -noverify -noautofsck -owners on
fi
mount_state="$(python3 "${0:A:h}/tools/image-mount-state.py" "$IMAGE" "$VOL")"
[[ "$mount_state" == mounted ]] || { print -u2 'Disk image did not mount at the configured location.'; exit 1; }
mkdir -p "$VOL/tmp" "$VOL/bin"
df -h "$VOL"
