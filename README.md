# SOLIDWORKS Maker on Mac

SOLIDWORKS for Makers on macOS with Wine.
Supports both Apple Silicon and Intel Macs.

![SOLIDWORKS on macOS](assets/solidworks.png)

## Install

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/lazy-jubei/solidworks-maker-mac/main/install.sh -o /tmp/solidworks-maker-install.sh && zsh /tmp/solidworks-maker-install.sh
```

Sign in to your SolidWorks Maker account in the Chrome window that opens and download the
3DEXPERIENCE Launcher. When setup finishes, open **SolidWorks** from Applications.

![The SolidWorks Maker installer window](assets/installer.png)

## Update

Run the [install command](#install) again and click **Update**. Your SOLIDWORKS installation,
settings and CAD files are kept.

To update Wine and graphics too, quit SOLIDWORKS first and select **Also update Wine patches
and browser graphics**.

## Details

The installer builds a patched Wine 11.16, then opens the Makers dashboard in a separate Chrome
so you can download SOLIDWORKS from Dassault Systèmes. It uses Apple's Command Line Tools and
MacPorts, and asks for an administrator password if MacPorts isn't installed yet.

If you force-quit SOLIDWORKS, its background processes are closed too, and you can open it
again right away.

### Graphics

On macOS 15 or newer, Enhanced Graphics is on by default with Apple Silicon or an AMD Radeon
(Intel), drawn through Metal by WineMetalGL. Tested on an M4 and an RX 6900 XT. Other Macs use
Wine's OpenGL.

### Options

Set these in `config.local.zsh`:

| Setting | Effect |
|---|---|
| `export SW_EMBEDDED_SIGNIN=0` | Open sign-in in its own window instead of inside the 3DEXPERIENCE dialog |
| `export SW_MAC_FILE_PANEL=0` | Use Wine's file dialogs instead of the macOS ones |
| `export SW_INTEL_ENHANCED_GRAPHICS=0` | Use Wine's standard OpenGL renderer |
| `export WINE_GL_BATCH=0` | Turn off batched OpenGL calls, if something draws wrong |
| `export SW_MAC_RESIZE_GRAVITY=0` | Stretch the previous frame while resizing a window |

The embedded sign-in and renderer settings need a Wine update to take effect. [More options](config.example.zsh).

Licensed under [LGPL-2.1-or-later](LICENSE). [Third-party notices](THIRD_PARTY_NOTICES.md).
