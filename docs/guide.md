# Guide

## Permissions

| Permission | Why | Without it |
| --- | --- | --- |
| Accessibility (macOS 27 calls it "Device Control and Data Access") | Finds the menu bar icons and clicks the one you pick. | Nothing is hidden; every icon stays in the menu bar. |
| Screen Recording (optional) | Photographs each icon in the menu bar, so the panel shows it as it really looks. Nothing is recorded or saved. | The panel shows app icons instead. |

The app asks for neither by itself: both are items in its right-click menu.

For Screen Recording, choose **Allow Screen Recording (optional, shows real icons)…** in that menu. System Settings opens with Not A Hot Dog in the Screen & System Audio Recording list. Turn its switch on and the app restarts. macOS then asks once whether the app may "bypass the system private window picker and directly access your screen and audio": click **Allow**. *(Observed on macOS 27.0.1 with a test build of 1.0.0.)*

## Privacy

No analytics and no accounts. The only network use is Sparkle's: its update check fetches the feed at `tommyent.github.io/notahotdog/appcast.xml`, and when an update is offered it fetches the release notes from the same site and the download from GitHub Releases. Sparkle asks for permission before it checks automatically, on the second launch (from Sparkle's source and documentation; not yet observed in this app). Debug logging is off unless you turn it on.

## How it works, and its limits

macOS 27 draws the whole menu bar as one window, so an app can no longer push other apps' icons off the screen. Not A Hot Dog instead asks the menu bar to show only an allowed list of apps, through a private macOS interface (`MenuBarClientCore`). That has consequences:

- Hiding is per app, not per icon: an app with two icons shows or hides both.
- A hidden icon comes back into the menu bar for as long as you use it, then hides again.
- On macOS 27.3, the menu bar's own Now Playing item disappears while icons are hidden. While something is playing, a waveform sits next to the hot dog. Click it and Now Playing comes back, and the hidden icons show until you move the pointer away from the top of the screen, or after a minute.
- On macOS 27.0.1, icon hiding also hid Apple's microphone indicator in a test (November 2026). On 27.3 the indicator stays visible.
- The interface is private, so a macOS update can break it. If it's missing, the icons simply stay visible. macOS 26 doesn't have it: there the app opens, but nothing is hidden.
- Quitting the app brings every icon back.

## Uninstall

1. Right-click the hot dog and turn off **Launch at Login**, then choose **Quit**. Your icons come back.
2. Move Not A Hot Dog from Applications to the Trash.
3. Optional: remove it from System Settings › Privacy & Security (Accessibility, Screen Recording), and run `defaults delete com.tommyent.notahotdog` in Terminal to remove its settings.

*The "Without it" column of the permissions table, the limits, and the uninstall steps describe the source. The native Now Playing item disappearing was observed separately on macOS 27.3.*

## Build

`./build.sh` builds and signs `build.noindex/Not A Hot Dog.app` (built with Xcode 27.2; it needs a Developer ID certificate). `scripts/release.sh` makes the notarized DMG and the update feed.

[Features and setup →](features.md)
