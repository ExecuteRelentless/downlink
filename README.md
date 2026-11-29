# Downlink

A free Mac app for finding and downloading torrents, laid out like Transmission. Search movies, TV, anime and games from several sources at once, watch your downloads in one list, and save them to any drive Finder shows: your Mac, a USB drive, a NAS share, or an online drive like iCloud Drive or Google Drive.

It's one download. The app carries everything it needs inside it, so there's no Node, npm or Terminal to set up. Sharing finished downloads with other people stays off unless you turn it on.

**Built on [torlink](https://github.com/baairon/torlink) by [bairon](https://bairon.dev)** ([@baaironn](https://x.com/baaironn) on X). torlink does the searching and downloading; Downlink is the Mac window on top of it. Thank you, bairon. torlink is MIT-licensed, and its licence (with every other bundled package's) ships inside the app.

People you download from can see your IP address. Please only download what you have the right to.

## Install

Download `Downlink-<version>.dmg` from the Releases page, open it and drag Downlink onto Applications. The app is free and not signed by Apple, so macOS asks you to confirm it once (macOS 15 wording):

1. Open Downlink from Applications. macOS says "“Downlink” Not Opened". Click Done.
2. Open System Settings > Privacy & Security. Under Security it says "“Downlink” was blocked to protect your Mac". Click Open Anyway (it is offered for about an hour).
3. In "Open “Downlink”?", click Open Anyway, then enter your password or use Touch ID.

Or, in Terminal instead: `xattr -dr com.apple.quarantine /Applications/Downlink.app`. "Is damaged and can't be opened" means the download was cut short: download it again. Each new copy of the app repeats these steps and macOS asks again for Downloads and local-network access; engine updates inside the app don't. Opened straight from the disk image (or from a copy macOS moved to a temporary place), the app first asks to be moved to Applications; Continue Anyway also works.

## What's inside

- **Node.js 24** from nodejs.org (`Contents/Helpers/node`, arm64 and x86_64), with its nodejs.org signature intact.
- **torlnk**, pinned by `engine/package-lock.json`, in `Contents/Resources/engine`.
- **npm** from the same Node release, in `Contents/Resources/npm`; it installs engine updates.
- Licences: `Contents/Resources/licenses` holds Node's licence and `THIRD_PARTY_NOTICES.txt` for every bundled package (Settings > Acknowledgements opens it).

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

Needs Xcode's Swift toolchain (Swift 6). The build scripts download Node from nodejs.org and torlnk with its dependencies from registry.npmjs.org, pinned and verified (`engine/versions.env` holds the Node sha256 values, the lockfile the package integrity). Nothing is installed globally. There is no Xcode project; open `Package.swift` in Xcode to edit.

```sh
swift test                      # see Testing below
scripts/make-engine.sh          # stage node, npm and the torlnk payload in the build cache
scripts/build-app.sh debug      # build.nosync/Downlink (Debug).app, this Mac's arch, id com.executerelentless.downlink.debug
scripts/build-app.sh release    # build.nosync/Downlink.app, universal, id com.executerelentless.downlink
scripts/make-release.sh         # build.nosync/Downlink-<version>.dmg and .sha256; prints the gh release command
ARCHS=arm64 scripts/make-release.sh   # thin Apple silicon DMG
scripts/bump-engine.sh 1.12.0 [24.23.0]  # pin a new torlnk (and node), regenerate the lockfile
swift scripts/make-icon.swift   # redraws Support/AppIcon.icns
```

- **Cache.** Downloads, the staged engine and the signing copy live in `~/Library/Caches/Downlink/build` (or `$DOWNLINK_BUILD_CACHE`); the newest staged engine is `engine/current`. Output goes to `build.nosync/` so iCloud doesn't sync it.
- **Payload.** `make-engine.sh` runs `npm ci --ignore-scripts` with no user or global npm config, then `bundletool prune` (by pattern: `node-datachannel`, torlnk's `preview`, `.bin`, non-darwin prebuilds, `*.bare`, `*.map`, type declarations), `bundletool notices` (fails on a licence outside the allowlist) and `bundletool manifest` (`engine.json`, and fails below the app's minimum torlnk).
- **Signing.** The native addons and the app are ad-hoc signed; node is left untouched. The bundle is signed in the cache, because iCloud's file provider tags folders under `~/Documents`, then copied to `build.nosync`. The cache copy (the one in the DMG) verifies with `codesign --verify --deep --strict`; the `build.nosync` copy only without `--strict`, because the file provider keeps tagging its folder. `spctl` rejects it, which is expected without notarisation.
- `swift run` has no bundle: set `DOWNLINK_NODE` and `DOWNLINK_ENGINE` (an engine folder, such as `~/Library/Caches/Downlink/build/engine/current/Resources/engine`) to run one; updates are then off.

Both bundles are ad-hoc signed, so macOS asks again for Downloads-folder and local-network access after each rebuild. The Debug build keeps its state apart from the release build because the bundle id differs.

## .torrent files and magnet links

Each download's `.torrent` is saved beside it (for a USB or online drive, once the file has moved there). Downlink can open `.torrent` files and `magnet:` links: if it isn't already the default, select a `.torrent` file in Finder, choose File > Get Info, set Open with to Downlink and click Change All; for magnet links, your browser asks the first time you click one.

## Search

All searches the 4 categories (games, movies, TV, anime) side by side and shows each one's results as it answers, because `torlnk search` prints nothing until its slowest source is done. Each source gets 8 seconds. Results come most seeded first, one row per torrent. A pasted release name with dots or underscores ("big.buck.bunny") is searched with spaces; a magnet link or info hash typed in the field is added instead of searched.

## Updating torlink

Search sources are compiled into torlnk, so a new or fixed source arrives by updating torlnk. Once a day the app asks registry.npmjs.org for the latest version and, when it is newer, offers an Update button in the toolbar (it never updates on its own; Settings > Check Now asks at once). The update:

1. installs that exact version with the bundled npm into `engine-updates/.staging-<id>` (no install scripts, no user npm config, the public registry, a 300 MB free-space check, five minutes at most, cancellable);
2. checks it: `--version` must print the version, then `serve` must answer `/health` in a throwaway state folder;
3. moves it into place and restarts the engine on it. Downloads pick up where they were.

A version that fails its check is recorded and not offered again. One whose `engines.node` needs a newer Node than the app carries asks for a newer app instead. If an updated engine fails to start, or quits within 10 seconds of its first start, the app falls back to the previous update or the built-in engine, says so in a banner, and drops the failing version. Before a new version first starts, the engine's state files are backed up, and they are put back if the older engine can't read what the newer one left. Settings > Revert to Built-In deletes the downloaded engines. A torlnk whose major version is above 1 runs with a one-line "newer than tested" note.

## Where things live

- Engine state: `~/Library/Application Support/<bundle id>/engine` (passed to torlnk as `TORLINK_STATE_DIR`), plus `engine.pid` beside it. Never torlink's own `~/Library/Application Support/torlink`.
- Downloads: `~/Downloads/Downlink` unless changed in Settings.
- Drives: `destinations.json` (where each item was asked to go, and why the app paused it) and `Staging/` beside `engine/`.
- Engine updates: `engine-updates/<version>/` (the newest two kept, plus `rejected.json`) and `engine-backups/<version>/` (state files saved before a newer engine's first start), beside `engine/`. npm's cache during an update: `~/Library/Caches/<bundle id>/npm`, emptied afterwards.
- `DOWNLINK_STATE_DIR` and `DOWNLINK_DOWNLOAD_DIR` override both, for verification runs; `DOWNLINK_NODE` and `DOWNLINK_ENGINE` the engine.

## Testing

`swift test` runs headless; it never opens a window and never touches `~/Downloads` or the app's real state.

- **Unit tests** cover the decoders (real `torlnk search` capture in `Tests/DownlinkKitTests/Fixtures`), `SearchRunner` against `fake-torlnk.sh` run through a stand-in node, the engine resolver and store, the update installer against a fake npm, the launch fallback through `AppModel` with fake engines, the Node gate, install-location checks, bundletool's notices, prune and manifest on hand-made `node_modules`, `verify-sha256.sh`, and the pure merger, transfer list, filter, sort, row text, action planning, poll policy, formatting, magnet and locator logic, and the drives logic (classifier, checks, bencode reader, staging, relocation in temp dirs, volume planner and state-file edits). No test mounts a disk or touches `/Volumes`, `~/Library/CloudStorage` or iCloud.
- **Engine tests** start a real `torlnk serve` from the staged payload (`scripts/make-engine.sh`) in temp dirs (no network: torlink only builds its torrent client on the first successful add). They include an engine restart with a new folder, the launch repair of an item on a missing drive, and a smoke suite: `--version` and the native prebuilds on every node slice this Mac can run (x86_64 under Rosetta), `serve` with `node-datachannel` pruned, and the updater's real self-test. They skip themselves until the payload is staged. Set `DOWNLINK_TEST_TORLNK=/path/to/torlnk` to run them against a different torlnk, say the newest npm release installed into a temp prefix; its node is `DOWNLINK_NODE`, else the staged node, else the first on PATH.
- **Network tier**, off by default: `DOWNLINK_NETWORK_TESTS=1 swift test --filter NetworkTierTests`. It does one live search and downloads part of Big Buck Bunny into a temp dir, then deletes it. It can raise the macOS firewall or local-network prompt, so run it only when you mean to.

After any test run, `pgrep -fl "torlnk.*serve|cli.cjs serve"` should print nothing.

## Checking new torlink releases

`scripts/upstream-watch.sh <owner/repo>` refreshes a private clone of this repo in `~/Library/Caches/Downlink/upstream-watch`, installs the newest `torlnk` from npm into a temp prefix and runs the tests against it, so a torlink release that would break the app shows up before anyone updates. A failure posts a macOS notification; the log is `~/Library/Logs/Downlink/upstream-watch.log`. To schedule it, copy the script out of `~/Documents` (launchd jobs can't read that folder without Full Disk Access), for example to `~/Library/Application Support/Downlink/`, and point a LaunchAgent with `StartCalendarInterval` at the copy.

## Credits and licence

- [torlink](https://github.com/baairon/torlink) by [bairon](https://bairon.dev), MIT. The search sources, the download engine and the `serve` API all come from it.
- [Node.js](https://nodejs.org) and npm, bundled unchanged.
- Every package inside the app is listed with its licence in `THIRD_PARTY_NOTICES.txt` (Settings > Acknowledgements).
- Downlink's own code is MIT; see `LICENSE`.
