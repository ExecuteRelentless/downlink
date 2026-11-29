# Torlink for Mac

A native SwiftUI front end for the installed `torlnk` CLI. The design and its decisions are in [docs/plan.md](docs/plan.md); the window follows [docs/ui-transmission-plan.md](docs/ui-transmission-plan.md).

## The window

One Transmission-style list holds every transfer, downloading or finished, with a filter bar above it (⌥⌘F filters by name) and a status bar below with the global rates. View > Compact View (⌘T) switches to one-line rows. Find Torrents (⌘F) opens search in its own window, and the Transfer Inspector (⌥⌘I) floats beside the list and follows the selection. Closing the main window quits, even with those windows open. The Dock icon shows the current download and upload rates unless that is turned off in Settings.

Sharing stays off by default: Resume and Resume All only restart paused or failed downloads, and a finished item is shared only through its Share button or menu item.

## Drives

Any folder Finder shows can take a download: the home disk, USB, SD and Thunderbolt drives, network shares, and online drives (iCloud Drive and the File Provider drives in `~/Library/CloudStorage`, such as Google Drive, OneDrive and Dropbox). The design is in [docs/drives-plan.md](docs/drives-plan.md).

- **Where things go.** Settings keeps one default folder. Find Torrents' Download button (its arrow), the Open panel and the Open Magnet Link sheet each offer "Download to" with the five most recent other folders. A dropped `.torrent` or ⌘V uses the default.
- **One engine folder.** torlnk takes its download folder at start, so a download to a different folder restarts the engine once. Downloads in flight then re-check the data already on disk ("Checking downloaded data…") before they carry on, which can take minutes for large items on a slow drive. Items keep the folder they were added with.
- **Checks.** Adding refuses a read-only drive (NTFS is read-only on a Mac), too little space (200 MB is kept free, and other downloads on the drive count), and a file bigger than the drive can hold (4 GB on FAT32). It warns, with Download Anyway, about names FAT and exFAT can't store and about a share that doesn't report free space. Once the engine has the file list it checks again and pauses the item if it won't fit.
- **Online drives are staged.** They download into `Staging` in the app's state folder, stop sharing as soon as they finish, and then move into the chosen folder (a clash gets "Name 2"). They are never shared from there. A failed move keeps the files in `Staging` and offers Try Again.
- **Drives that go away.** Ejecting pauses that drive's downloads so Finder can finish (Transfers > Pause Downloads on "Drive" is the reliable way). Unplugging pauses them with a banner, and they carry on when the same drive comes back, even at a new path. At every engine start, items on a missing drive are set paused first, so nothing is ever written to the boot disk in their place.
- **Permissions.** Right after a folder is chosen, the app creates it and writes and deletes a test file, so any macOS privacy prompt appears then and names the app; the engine runs as its child. Ad-hoc builds re-prompt after each rebuild. If macOS refuses, the alert links to System Settings > Privacy & Security > Files and Folders.

## Build

Needs Xcode's Swift toolchain (Swift 6), nothing else. There is no Xcode project; open `Package.swift` in Xcode to edit.

```sh
swift test                     # see Testing below
scripts/build-app.sh debug     # build/Torlink (Debug).app, bundle id com.executerelentless.torlink.debug
scripts/build-app.sh release   # build/Torlink.app, bundle id com.executerelentless.torlink
swift scripts/make-icon.swift  # redraws Support/AppIcon.icns
```

Both bundles are ad-hoc signed, so macOS asks again for Downloads-folder and local-network access after each rebuild. The Debug build keeps its state apart from the release build because the bundle id differs.

## Updating torlink

Search sources are compiled into torlnk, so the app follows whatever torlnk is installed: a new or fixed source arrives by updating torlnk. Once a day the app asks registry.npmjs.org for the latest version and, when it is newer, offers an Update button in the toolbar (it never updates on its own). The button runs, with the npm beside your node:

```sh
npm install -g torlnk@latest --ignore-scripts
npm rebuild node-datachannel   # in "$(npm root -g)/torlnk"; best effort
```

`--ignore-scripts` is needed because a plain `npm i -g torlnk` (and `torlnk update`) can fail on a dependency's `npx only-allow pnpm` preinstall. When the install folder isn't writable (root-owned `/usr/local`, nix), the app shows the command to copy instead. A torlnk whose major version is above 1 runs with a one-line "newer than tested" note.

## Where things live

- Engine state: `~/Library/Application Support/<bundle id>/engine` (passed to torlnk as `TORLINK_STATE_DIR`), plus `engine.pid` beside it. Never torlink's own `~/Library/Application Support/torlink`.
- Downloads: `~/Downloads/torlink` unless changed in Settings.
- Drives: `destinations.json` (where each item was asked to go, and why the app paused it) and `Staging/` beside `engine/`.
- `TORLINK_MAC_STATE_DIR` and `TORLINK_MAC_DOWNLOAD_DIR` override both, for verification runs.

## Testing

`swift test` runs headless; it never opens a window and never touches `~/Downloads` or the app's real state.

- **Unit tests** cover the decoders (real `torlnk search` capture in `Tests/TorlinkKitTests/Fixtures`), `ToolLocator` on fake install trees, `SearchRunner` against `fake-torlnk.sh`, and the pure merger, transfer list, filter, sort, row text, action planning, poll policy, formatting, magnet and locator logic, and the drives logic (classifier, checks, bencode reader, staging, relocation in temp dirs, volume planner and state-file edits). No test mounts a disk or touches `/Volumes`, `~/Library/CloudStorage` or iCloud.
- **Engine tests** start a real `torlnk serve` in temp dirs (no network: torlink only builds its torrent client on the first successful add). They include an engine restart with a new folder and the launch repair of an item on a missing drive. They skip themselves when torlnk isn't installed. Set `TORLINK_MAC_TEST_TORLNK=/path/to/torlnk` to run them against a different torlnk, say the newest npm release installed into a temp prefix; its node is found beside it or the usual way.
- **Network tier**, off by default: `TORLINK_NETWORK_TESTS=1 swift test --filter NetworkTierTests`. It does one live search and downloads part of Big Buck Bunny into a temp dir, then deletes it. It can raise the macOS firewall or local-network prompt, so run it only when you mean to.

After any test run, `pgrep -fl "torlnk.*serve|cli.cjs serve"` should print nothing.

## Keeping a fork current

`scripts/upstream-watch.sh <fork owner/repo>` merges upstream `main` into your fork (`gh repo sync`), refreshes a private clone of the fork in `~/Library/Caches/Torlink/upstream-watch`, installs the newest `torlnk` into a temp prefix and runs these tests against it. A failure posts a macOS notification; the log is `~/Library/Logs/Torlink/upstream-watch.log`. It runs locally, so the fork never needs GitHub Actions. To schedule it, copy the script out of `~/Documents` (launchd jobs can't read that folder without Full Disk Access), for example to `~/Library/Application Support/Torlink/`, and point a LaunchAgent with `StartCalendarInterval` at the copy.
