- **Now Playing stays reachable.** While icons are hidden and something is playing, a waveform sits next to the hot dog. Click it and Now Playing comes back. The hidden icons show too, until you move the pointer away from the top of the screen.
- **Late icons get hidden too.** Icons from apps that launch, relaunch or show up while hidden icons are revealed are hidden again, and only icons the drop-down can show are hidden.
- **Your icons come back if Accessibility is turned off**, and hiding no longer gets stuck after a hiccup.
- **Fixes from a code review**, among them clicks on an icon that has just disappeared, Focus changes, and Macs with two displays.

Tested on macOS 27.3 (in beta as of November 2026) on Apple silicon. It also opens on macOS 26.7.3 but can't hide icons there. To check the download, run `shasum -a 256 -c NotAHotDog-1.1.0.dmg.sha256` in the folder that holds both files.
