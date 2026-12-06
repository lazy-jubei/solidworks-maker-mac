# SOLIDWORKS Maker on Mac

SOLIDWORKS for Makers on macOS with Wine.
Supports both Apple Silicon and Intel Macs.

![SOLIDWORKS on macOS with an extruded part](assets/solidworks.png)

## Install

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/lazy-jubei/solidworks-maker-mac/main/install.sh -o /tmp/solidworks-maker-install.sh && zsh /tmp/solidworks-maker-install.sh
```

The installer window walks you through setup, and Chrome opens only for the two steps that
need it. First, sign in to your SolidWorks Maker account and download the 3DEXPERIENCE
Launcher. Near the end, click **Install** next to **SOLIDWORKS Design** (and **Allow** if Chrome
asks), then click **Next** through the SolidWorks installer. When setup finishes, open
**SolidWorks** from Applications.

![The SolidWorks Maker installer window](assets/installer.png)

## Update

Run the [install command](#install) again and click **Update**. Your SOLIDWORKS installation,
settings and CAD files are kept. Quit SOLIDWORKS first: the update also rebuilds the Wine
patches and browser graphics.

## Uninstall

Run the [install command](#install) again and click **Uninstall…**. The installer finds the
installation (its usual folder, the SolidWorks app in Applications, or the mounted disk image)
or asks you to choose its folder, lists what it removes, and moves everything to the Trash, so
you can restore it until you empty the Trash. This includes SOLIDWORKS and anything saved
inside Wine; CAD files saved on your Mac outside the disk image are kept.

## Details

The installer builds a patched Wine 11.16, then opens the Makers dashboard in a separate Chrome
so you can download SOLIDWORKS from Dassault Systèmes. It uses Apple's Command Line Tools and
MacPorts, and asks for an administrator password if MacPorts isn't installed yet.
Wine, its compiler and the dashboard browser run from local Application Support.

If you force-quit SOLIDWORKS, its background processes are closed too, and you can open it
again right away.

### Graphics

On macOS 15 or newer, Enhanced Graphics is on by default with Apple Silicon or an AMD Radeon
(Intel), drawn through Metal by WineMetalGL. Tested on an M4 and an RX 6900 XT. Other Macs use
Wine's OpenGL.

### Options

Sign-in opens inside the 3DEXPERIENCE dialog, files open and save through the macOS panel, and
Enhanced Graphics and batched OpenGL are on where supported. To turn one off, add its line to
`config.local.zsh`:

| Setting | Turns off |
|---|---|
| `export SW_EMBEDDED_SIGNIN=0` | Sign-in inside the 3DEXPERIENCE dialog; it opens in its own window instead |
| `export SW_MAC_FILE_PANEL=0` | The macOS open and save panel; Wine's dialogs are used instead |
| `export SW_INTEL_ENHANCED_GRAPHICS=0` | Enhanced Graphics; Wine's standard OpenGL is used instead |
| `export WINE_GL_BATCH=0` | Batched OpenGL calls, if something draws wrong |
| `export SW_MAC_RESIZE_GRAVITY=0` | The window colour shown while resizing; the previous frame is stretched instead |

Changing the sign-in or renderer setting takes a Wine update. [More options](config.example.zsh).

Licensed under [LGPL-2.1-or-later](LICENSE). [Third-party notices](THIRD_PARTY_NOTICES.md).
