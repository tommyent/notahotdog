- **Now Playing stays reachable.** On macOS 27.3 the menu bar's own Now Playing item disappears while icons are hidden. A waveform now appears next to the hot dog while something plays; click it and the Now Playing item comes back for a moment.
- **Late icons get hidden too.** Icons from apps that launch, relaunch or show up while hidden icons are revealed are hidden again, and only icons the drop-down can show are hidden.
- **Your icons come back if Accessibility is turned off**, and hiding no longer gets stuck after a hiccup.
- **Fixes from a code review**, among them clicks on an icon that has just disappeared, Focus changes, and Macs with two displays.

Tested on macOS 27.3 (in beta as of November 2026) on Apple silicon. It also opens on macOS 26.7.3 but can't hide icons there. To check the download, run `shasum -a 256 -c NotAHotDog-1.1.0.dmg.sha256` in the folder that holds both files.
