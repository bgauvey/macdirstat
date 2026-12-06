# MacDirStat

A visual disk-usage explorer for macOS, in the spirit of WinDirStat.

- **Pick a partition** (or any folder). Every file on it is scanned with `fts(3)`, staying on that partition.
- **Explorer tree**: folders first, then files, each sorted by size (click column headers to sort by name, size, file count or modified date; toggle *Folders First* in the toolbar). Shows each item's % of its parent, size, file count and modification date.
- **Cushion treemap**: every file is a tile whose area is proportional to its size, colored by file type and shaded like WinDirStat. Clicking a tile selects it in the tree; selecting in the tree outlines the tile. Double-click to zoom into a folder; use the toolbar or the Treemap menu to zoom in and out.
- **Extension list**: total size and count per file type. Select one to highlight those files in the treemap.
- **File operations** (right-click in the tree or treemap): Open, Reveal in Finder, Copy Path, Copy To…, Move To…, Rename…, Move to Trash (⌘⌫), Delete Permanently (⌥⌘⌫), Refresh, Zoom Treemap Here. Before showing each action, the app checks the permissions you actually have (read access for copy; write access to the parent folder, including sticky-bit rules, for move, rename and delete).
- **Elevated permissions**: if your account is an administrator (so it can use sudo), actions you aren't allowed to do appear as "… (Administrator)" and run after the standard macOS password prompt. You can also relaunch the whole app as root (toolbar lock button) so it can scan folders that are otherwise unreadable.

Sizes are *allocated* sizes (`st_blocks × 512`), so sparse and compressed files count what they really use on disk, and hard links are counted once.

## Build

Requires macOS 14+ and the Swift toolchain. Xcode is not required.

```sh
scripts/build.sh          # release build -> build/MacDirStat.app
scripts/build.sh debug    # debug build
open build/MacDirStat.app
```

`scripts/build.sh` calls `swiftc` directly. `Package.swift` is also provided, so `swift build` / `swift run` or opening the folder in Xcode works on a toolchain whose SwiftPM is healthy.

## Running with elevated permissions

Any of these works:

1. Click **Run as Administrator** (lock icon) in the toolbar. You'll be asked for your password, and the app relaunches as root, rescanning the current location.
2. From Terminal: `scripts/run-elevated.sh [path]`, which runs `sudo build/MacDirStat.app/Contents/MacOS/MacDirStat --scan <path>`.
3. Stay unprivileged and use the "(Administrator)" variants of individual actions.

Note that macOS privacy protection (TCC) applies even to root. For complete results, grant **Full Disk Access** to MacDirStat, or to Terminal if you launch it from there: System Settings → Privacy & Security → Full Disk Access. The volume picker has a button that opens that pane.

## The boot volume

On APFS, `/` is the sealed, read-only System volume, and your data lives on the Data volume (`/System/Volumes/Data`), which is stitched into `/Users`, `/Applications`, `/private` and so on via firmlinks. When you scan `/`, MacDirStat follows both devices and skips `/System/Volumes` so nothing is counted twice. Other mounted volumes inside the tree appear as "(other volume — not scanned)".

## Layout

| File | Purpose |
| --- | --- |
| `Scanner.swift` | `fts`-based scanner, extension registry, progress |
| `FileNode.swift` | Compact tree node (millions of them for a full disk) |
| `Treemap.swift` | Squarified layout, hit-testing, cushion renderer |
| `TreemapView.swift` | AppKit view that renders off the main thread and handles mouse |
| `FileOutlineView.swift` | NSOutlineView explorer, sorting, context menu, shortcuts |
| `AppModel.swift` | State, scanning, file operations, permission checks |
| `Privilege.swift` | Admin detection, authorized commands, relaunch as root |
| `Views.swift` | SwiftUI shell: volume picker, progress, explorer layout |
