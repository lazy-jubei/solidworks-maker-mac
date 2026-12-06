#!/usr/bin/env python3
"""Read-only validation of a configured hdiutil image and mount-point pair.

  image-mount-state.py <disk image> <mount point>   prints mounted or unmounted
  image-mount-state.py --backing <mount point>      prints the image mounted there, if any
"""
import os
import plistlib
import subprocess
import sys


def backing_image(images, volume):
    """The disk image mounted at volume, or None."""
    if not isinstance(images, list):
        raise ValueError('Invalid disk-image inventory')
    volume = os.path.realpath(volume)
    for item in images:
        for entity in item.get('system-entities', []):
            point = entity.get('mount-point')
            if point and os.path.realpath(point) == volume:
                return item.get('image-path')
    return None


def mount_state(images, image, volume, exists=os.path.lexists):
    if not isinstance(images, list):
        raise ValueError('Invalid disk-image inventory')
    image, volume = os.path.realpath(image), os.path.realpath(volume)
    attached = False
    mounted = False
    for item in images:
        backing = item.get('image-path')
        same_image = bool(backing) and os.path.realpath(backing) == image
        attached |= same_image
        for entity in item.get('system-entities', []):
            point = entity.get('mount-point')
            if point and os.path.realpath(point) == volume:
                if not same_image:
                    raise ValueError(f'Requested mount point belongs to a different disk image ({backing})')
                mounted = True
    if mounted:
        return 'mounted'
    if attached:
        raise ValueError('Configured disk image is already attached at another location')
    if exists(volume):
        raise ValueError('Requested mount point exists but is not a mount of the configured disk image')
    return 'unmounted'


if __name__ == '__main__':
    args = sys.argv[1:]
    if len(args) != 2:
        raise SystemExit('Usage: image-mount-state.py <disk image> <mount point> | --backing <mount point>')
    try:
        inventory = plistlib.loads(subprocess.check_output(['hdiutil', 'info', '-plist']))
        if args[0] == '--backing':
            print(backing_image(inventory.get('images'), args[1]) or '')
        else:
            print(mount_state(inventory.get('images'), args[0], args[1]))
    except (OSError, ValueError, TypeError, AttributeError, subprocess.CalledProcessError) as exc:
        raise SystemExit(f'Storage check failed: {exc}')
