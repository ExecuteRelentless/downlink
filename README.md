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

Or, in Terminal instead: `xattr -dr com.apple.quarantine /Applications/Downlink.app`. "Is damaged and can't be opened" means the download was cut short: download it again. Each copy you download by hand repeats these steps; updates installed from inside the app (Downlink 1.2.0 and later) don't. macOS asks again for Downloads and local-network access after each new copy, and engine updates inside the app don't. Opened straight from the disk image (or from a copy macOS moved to a temporary place), the app first asks to be moved to Applications; Continue Anyway also works.

## What's inside

- **Node.js 24** from nodejs.org (`Contents/Helpers/node`, arm64 and x86_64), with its nodejs.org signature intact.
- **torlnk**, pinned by `engine/package-lock.json`, in `Contents/Resources/engine`. Its own code is rebuilt from torlink's source at the pinned commit with Downlink's patches applied (`engine/patches`, which add per-file selection to `serve`), so it is torlink modified by Downlink; `Contents/Resources/licenses/TORLINK-PATCHES.txt` names the commit and the patches, which ship beside it.
- **npm** from the same Node release, in `Contents/Resources/npm`; it installs engine updates.
- **yt-dlp** (`yt-dlp_macos` universal binary, Unlicense) and **FFmpeg + LAME** (LGPL v2.1 static universal binary, built from source) in `Contents/Helpers/`, used by the Music feature.
- Licences: `Contents/Resources/licenses` holds Node's, yt-dlp's and FFmpeg's licences plus `THIRD_PARTY_NOTICES.txt` for every bundled package (Settings > Acknowledgements opens it).

## The window

One Transmission-style list holds every transfer, downloading or finished, with a filter bar above it (⌥⌘F filters by name) and a status bar below with the global rates. View > Compact View (⌘T) switches to one-line rows. Find Torrents (⌘F) opens search in its own window, and the Transfer Inspector (⌥⌘I) floats beside the list and follows the selection. Closing the main window quits, even with those windows open. The Dock icon shows the current download and upload rates unless that is turned off in Settings.

Sharing stays off by default: Resume and Resume All only restart paused or failed downloads, and a finished item is shared only through its Share button or menu item.

## Drives

Any folder Finder shows can take a download: the home disk, USB, SD and Thunderbolt drives, network shares, and online drives (iCloud Drive and the File Provider drives in `~/Library/CloudStorage`, such as Google Drive, OneDrive and Dropbox). The design is in [docs/drives-plan.md](docs/drives-plan.md).

- **Where things go.** Settings keeps one default folder. Find Torrents' Download button (its arrow), the Open panel and the Open Magnet Link sheet each offer "Download to" with the five most recent other folders. A dropped `.torrent` or ⌘V uses the default.
- **One engine folder.** torlnk takes its download folder at start, so a download to a different folder restarts the engine once. Downloads in flight then re-check the data already on disk ("Checking downloaded data…") before they carry on, which can take minutes for large items on a slow drive. Items keep the folder they were added with.
- **Checks.** Adding refuses a read-only drive (NTFS is read-only on a Mac), too little space (200 MB is kept free, and other downloads on the drive count), and a file bigger than the drive can hold (4 GB on FAT32). It warns, with Download Anyway, about names FAT and exFAT can't store and about a share that doesn't report free space. Once the engine has the file list it checks again and pauses the item if it won't fit.
- **Online drives are staged.** So are exFAT, FAT and Mac OS Extended (HFS+) drives, which can't hold sparse files. They download into `Staging` in the app's state folder, stop sharing as soon as they finish, and then move into the chosen folder (a clash gets "Name 2"). They are never shared from there. A failed move keeps the files in `Staging` and offers Try Again.
- **Drives that go away.** Ejecting pauses that drive's downloads so Finder can finish (Transfers > Pause Downloads on "Drive" is the reliable way). Unplugging pauses them with a banner, and they carry on when the same drive comes back, even at a new path. At every engine start, items on a missing drive are set paused first, so nothing is ever written to the boot disk in their place.
- **Permissions.** Right after a folder is chosen, the app creates it and writes and deletes a test file, so any macOS privacy prompt appears then and names the app; the engine runs as its child. Ad-hoc builds re-prompt after each rebuild. If macOS refuses, the alert links to System Settings > Privacy & Security > Files and Folders.

## Build

Needs Xcode's Swift toolchain (Swift 6). The build scripts download Node from nodejs.org and torlnk with its dependencies from registry.npmjs.org, pinned and verified (`engine/versions.env` holds the Node sha256 values, the lockfile the package integrity). Nothing is installed globally. There is no Xcode project; open `Package.swift` in Xcode to edit.

```sh
swift test                      # see Testing below
scripts/make-engine.sh          # stage node, npm and the torlnk payload in the build cache
scripts/build-app.sh debug      # build.nosync/Downlink (Debug).app, this Mac's arch, id com.executerelentless.downlink.debug
scripts/build-app.sh release    # build.nosync/Downlink.app, universal, id com.executerelentless.downlink
scripts/make-release.sh --notes-file notes.md  # DMG, .sha256 and signed update.json; prints the gh release command
ARCHS=arm64 scripts/make-release.sh   # thin Apple silicon DMG
scripts/bump-engine.sh 1.12.0 [24.23.0]  # pin a new torlnk (and node), regenerate the lockfile, check the patches apply
scripts/torlink-src.sh test     # patched torlink source: typecheck and vitest (refresh rewrites engine/patches)
swift scripts/make-icon.swift   # redraws Support/AppIcon.icns
```

- **Cache.** Downloads, the staged engine and the signing copy live in `~/Library/Caches/Downlink/build` (or `$DOWNLINK_BUILD_CACHE`); the newest staged engine is `engine/current`. Output goes to `build.nosync/` so iCloud doesn't sync it.
- **Payload.** `make-engine.sh` runs `npm ci --ignore-scripts` with no user or global npm config, then builds torlnk's `dist/` from source (`torlink-src.sh build`: the commit pinned in `engine/versions.env`, `engine/patches` applied with `git am`, torlink's own lockfile for its build tools, typecheck, tsup) over the npm one, then `bundletool prune` (by pattern: `node-datachannel`, torlnk's `preview`, `.bin`, non-darwin prebuilds, `*.bare`, `*.map`, type declarations), `bundletool notices` (fails on a licence outside the allowlist) and `bundletool manifest` (`engine.json` with the engine's `features`, and fails below the app's minimum torlnk). Built unpatched, the source reproduces npm's `dist/index.js` byte for byte (checked once for 1.11.1; `cli.cjs` and `webrtc-stub.mjs` differ only in npm's CRLF line endings).
- **Signing.** The native addons and the app are ad-hoc signed; node is left untouched. The bundle is signed in the cache, because iCloud's file provider tags folders under `~/Documents`, then copied to `build.nosync`. The cache copy (the one in the DMG) verifies with `codesign --verify --deep --strict`; the `build.nosync` copy only without `--strict`, because the file provider keeps tagging its folder. `spctl` rejects it, which is expected without notarisation.
- `swift run` has no bundle: set `DOWNLINK_NODE` and `DOWNLINK_ENGINE` (an engine folder, such as `~/Library/Caches/Downlink/build/engine/current/Resources/engine`) to run one; updates are then off.

Both bundles are ad-hoc signed, so macOS asks again for Downloads-folder and local-network access after each rebuild. The Debug build keeps its state apart from the release build because the bundle id differs.

## .torrent files and magnet links

Each download's `.torrent` is saved beside it (for a USB or online drive, once the file has moved there). Downlink can open `.torrent` files and `magnet:` links: if it isn't already the default, select a `.torrent` file in Finder, choose File > Get Info, set Open with to Downlink and click Change All; for magnet links, your browser asks the first time you click one.

## Picking files

Everything in a torrent downloads unless you say otherwise; a click on Download, a pasted magnet and a dropped `.torrent` take every file, as before. To take only some files:

- **In the list.** Choose Files… (right-click a download, or the Transfers menu) opens the inspector's Files tab: every file with a checkbox, its folder, size and progress. A change applies a moment after the last click; the last checked file can't be cleared, and taking on more files runs the space check first. A partial item's row ends "· 8 of 12 files" and the inspector's Size reads "4.20 GB chosen of 31.5 GB". Finished items show the list read-only: to get other files, remove the item and add it again.
- **Opening one `.torrent`** with more than one file shows the files, all checked, with where to download. Several opened at once add everything.
- **Search results and magnet links.** The Download button's menu and the Open Magnet Link sheet offer Choose Files…: the item is added, reads "Choose files to start" while torlink fetches the file list, and the sheet opens when it arrives. Cancel removes the item.

Skipped files next to chosen ones may leave a small stub on the drive, because torrent pieces cross file boundaries; Downlink leaves those alone (as Transmission does). Items on USB drives that can't hold sparse files and on online drives move only the chosen files. Space checks, the file-size limit and Open (which plays the largest video or audio file) count only the chosen files. A finished partial item shares the files it has.

File picking needs torlink's `serve` to support it, which Downlink's own build of torlink does (see What's inside); torlink from npm doesn't yet.

## Search

All searches the 4 categories (games, movies, TV, anime) side by side and shows each one's results as it answers, because `torlnk search` prints nothing until its slowest source is done. Each source gets 8 seconds. Results come most seeded first, one row per torrent. A pasted release name with dots or underscores ("big.buck.bunny") is searched with spaces; a magnet link or info hash typed in the field is added instead of searched.

## Music

Paste a Spotify link (track, album, playlist, or artist) in the Music view (toolbar or `⇧⌘M`) to resolve the track list from Spotify's public web pages without needing a Spotify account or API key. Each track is matched on YouTube by duration and official/Topic audio preference, downloaded with the bundled `yt-dlp`, and tagged (`title`, `artist`, `album`, `track`, `disc`, `year`, cover art) with the bundled LGPL `ffmpeg`. Files default to M4A/AAC (stream-copied without re-encoding when possible), with an MP3 option in Settings, and save to `~/Downloads/Downlink/Music/` (single tracks as `<Artist> - <Title>.<ext>`, playlists/artists in one folder as `<Artist> - <Title>.<ext>`, albums in one folder as `<NN> - <Title>.<ext>`). Download only music you have the rights to.

## Updating Downlink

Once a day Downlink sends one request to github.com for the latest release's `update.json`, which sends nothing about you. When a newer Downlink is out, a banner at the top of the window says so; What's New shows its notes. Nothing installs on its own:

1. **Install** downloads the disk image in the background while you keep working (Cancel stops it).
2. **Restart to Update** quits Downlink, puts the new copy in place of the old one with the same name, and reopens it. Downloads pause and pick up when it reopens. If any are running, it asks first.

Every update is checked against the developer's signing key before the download starts, and the disk image must match the signed size and SHA-256 before it is opened. A replayed older release is never installed. The updated app opens without the Open Anyway steps, but macOS will probably ask again for access to your Downloads folder and local network.

Settings > "Check for Downlink updates automatically" turns the daily check off; Downlink > Check for Updates… (also in the menu bar menu) asks at once. If macOS stops Downlink from replacing itself, the banner says how: turn on Downlink in System Settings > Privacy & Security > App Management, or open the disk image and drag Downlink to Applications. A copy running from the disk image, from a folder you can't write to, or with less than 700 MB free says so and links to the newest download instead.

**Versions 1.1.0 and earlier have no updater.** Download 1.2.0 or later by hand once (the usual Open Anyway steps); after that, updates arrive in the app.

The design is in [docs/self-update-plan.md](docs/self-update-plan.md).

### Releasing (maintainer)

1. Once only, with care: `scripts/make-update-key.sh` makes the Ed25519 signing key, stores it in the login keychain (service `downlink-update-signing-key`; `DOWNLINK_UPDATE_KEY_FILE=<path outside the repo>` stores it in a file instead), and prints the public key line for `Sources/DownlinkKit/AppUpdate/UpdateTrust.swift`. Back the private key up in a password manager: without it, every user has to update by hand once.
2. Bump `APP_VERSION` (and `APP_BUILD`) in `engine/versions.env`. Every release must.
3. Write the release notes in a markdown file. They are signed into `update.json`, so later edits on GitHub don't reach the app.
4. `scripts/make-release.sh --notes-file notes.md` builds the universal DMG, its `.sha256` and `build.nosync/update.json`. It stops if there is no key, and `bundletool update-sign` refuses to write an `update.json` the app's own verifier wouldn't accept.
5. Run the `gh release create` command it prints. The release must carry `update.json`, or the updater can't see it.

**Key rotation.** Make the new key, list both public keys in `UpdateTrust.publicKeys`, and ship that release signed with the old key. Later releases are signed with the new one.

**Rehearsal.** `DOWNLINK_UPDATE_BASE=file:///path/to/build.nosync/` (or an https URL) makes the app read `update.json` and the disk image from there; the signature check stays on. Open the installed app with it set, for example `DOWNLINK_UPDATE_BASE=file://$PWD/build.nosync/ /Applications/Downlink.app/Contents/MacOS/Downlink`. To rehearse with a throwaway key, sign with `DOWNLINK_UPDATE_KEY_FILE` and set `DOWNLINK_UPDATE_EXTRA_TRUST=<its public key>` for `make-release.sh`; the shipped app refuses such an `update.json`.

Development builds have the updater off: `swift run` (no bundle), the Debug bundle id, or an empty `UpdateTrust.publicKeys`. Settings says which.

## Updating torlink

Search sources are compiled into torlnk, so a new or fixed source arrives by updating torlnk. Once a day the app asks registry.npmjs.org for the latest version and, when it is newer, offers an Update button in the toolbar (it never updates on its own; Settings > Check Now asks at once). The update:

1. installs that exact version with the bundled npm into `engine-updates/.staging-<id>` (no install scripts, no user npm config, the public registry, a 300 MB free-space check, five minutes at most, cancellable);
2. checks it: `--version` must print the version, then `serve` must answer `/health` in a throwaway state folder;
3. moves it into place and restarts the engine on it. Downloads pick up where they were.

While the built-in engine carries the file picking patch, npm releases are not offered: none of them can pick files, so each would only be turned down. Settings names a newer one instead ("torlink 1.13.0 is out. It arrives with the next Downlink update."), and new torlink versions arrive with Downlink updates, prepared by the daily upstream watch below. As a backstop, the install check still reads the engine's `/health` features and turns down a release missing one the built-in engine has. Updates installed by earlier versions of the app carry no features and are deleted at launch. If upstream torlink adds the same API, one Downlink release drops the patch and empties `ENGINE_FEATURES` in `engine/versions.env`, and the npm offers come back.

A version that fails its check is recorded and not offered again. One whose `engines.node` needs a newer Node than the app carries asks for a newer app instead. If an updated engine fails to start, or quits within 10 seconds of its first start, the app falls back to the previous update or the built-in engine, says so in a banner, and drops the failing version. Before a new version first starts, the engine's state files are backed up, and they are put back if the older engine can't read what the newer one left. Settings > Revert to Built-In deletes the downloaded engines. A torlnk whose major version is above 1 runs with a one-line "newer than tested" note.

## Where things live

- Engine state: `~/Library/Application Support/<bundle id>/engine` (passed to torlnk as `TORLINK_STATE_DIR`), plus `engine.pid` beside it. Never torlink's own `~/Library/Application Support/torlink`.
- Downloads: `~/Downloads/Downlink` unless changed in Settings.
- Drives: `destinations.json` (where each item was asked to go, and why the app paused it) and `Staging/` beside `engine/`.
- Engine updates: `engine-updates/<version>/` (the newest two kept, plus `rejected.json`) and `engine-backups/<version>/` (state files saved before a newer engine's first start), beside `engine/`. npm's cache during an update: `~/Library/Caches/<bundle id>/npm`, emptied afterwards.
- Downlink updates: `app-updates/` beside `engine/` holds the last verified `update.json`, the downloaded `Downlink-<version>.dmg` (and its `.part` while downloading), `swap.sh`, `install-result` and `install.log`. While Restart to Update runs, the new copy waits in a hidden `.Downlink-update-<id>.noindex` folder beside the app for a few seconds.
- `DOWNLINK_STATE_DIR` and `DOWNLINK_DOWNLOAD_DIR` override both, for verification runs; `DOWNLINK_NODE` and `DOWNLINK_ENGINE` the engine.

## Testing

`swift test` runs headless; it never opens a window and never touches `~/Downloads` or the app's real state.

- **Unit tests** cover the decoders (real `torlnk search` capture in `Tests/DownlinkKitTests/Fixtures`), `SearchRunner` against `fake-torlnk.sh` run through a stand-in node, the engine resolver and store, the update installer against a fake npm, the launch fallback through `AppModel` with fake engines, the Node gate, install-location checks, bundletool's notices, prune and manifest on hand-made `node_modules`, `verify-sha256.sh`, and the pure merger, transfer list, filter, sort, row text, action planning, poll policy, formatting, magnet and locator logic, and the drives logic (classifier, checks, bencode reader, staging, relocation in temp dirs, volume planner and state-file edits). No test touches `/Volumes`, `~/Library/CloudStorage` or iCloud, and none mounts a disk unless asked (below).
- **Downlink updater tests** sign manifests with keypairs made in the test (never the keychain) and cover the verifier, the version and macOS checks, the capped and hashed download, the install plan, the stager against fake `hdiutil`/`codesign`/`ditto`, `swap.sh` on temp dirs with a stub open command (swap, rollback, a move refused by a read-only parent, a still-running app, odd names), the detached launcher's file descriptors, the `AppUpdater` phase machine with fakes, and `bundletool update-sign` through the app's verifier. Nothing goes to the network, `/Applications` or `/usr/bin/open`. `DOWNLINK_DMG_TESTS=1 swift test --filter AppUpdateStager` also stages from a real 1 MB disk image mounted at a temp folder and detached.
- **Engine tests** start a real `torlnk serve` from the staged payload (`scripts/make-engine.sh`) in temp dirs (no network: torlink only builds its torrent client on the first successful add). They include an engine restart with a new folder, the launch repair of an item on a missing drive, and a smoke suite: `--version` and the native prebuilds on every node slice this Mac can run (x86_64 under Rosetta), `serve` with `node-datachannel` pruned, the updater's real self-test and `/health` features against `engine.json`, and a real-engine file-picking test: a second engine runs `torlnk seed` on a three-file folder and the engine under test fetches files 0 and 2 through a magnet with `x.pe=127.0.0.1:<port>`, both bound to `lo0`, so nothing leaves the Mac. They skip themselves until the payload is staged. Set `DOWNLINK_TEST_TORLNK=/path/to/torlnk` to run them against a different torlnk, say the newest npm release installed into a temp prefix; its node is `DOWNLINK_NODE`, else the staged node, else the first on PATH.
- **Network tier**, off by default: `DOWNLINK_NETWORK_TESTS=1 swift test --filter NetworkTierTests`. It does one live search and downloads part of Big Buck Bunny into a temp dir, then deletes it. It can raise the macOS firewall or local-network prompt, so run it only when you mean to.

- **The torlink patch** has its own tests in torlink's suite: `scripts/torlink-src.sh test` checks out the pinned commit with `engine/patches` applied and runs typecheck and vitest. In that checkout, `npx tsx scripts/verify-file-selection.ts` runs two real webtorrent clients on loopback and proves a partial selection finishes, leaves the skipped middle file incomplete, survives a restart and can be widened. After changing the patch there, commit and run `torlink-src.sh refresh`.

After any test run, `pgrep -fl "torlnk.*serve|cli.cjs (serve|seed)|swap.sh"` should print nothing.

## Checking new torlink releases

`scripts/upstream-watch.sh <owner/repo>` refreshes a private clone of this repo in `~/Library/Caches/Downlink/upstream-watch`, installs the newest `torlnk` from npm into a temp prefix and runs the tests against it, and checks that `engine/patches` still apply to its tag. When that release is newer than the pin, it also prepares the engine the next Downlink release would ship, in the clone and its own build cache: `bump-engine.sh`, torlink's tests with the patch, `make-engine.sh`, then the app's tests. It never commits, pushes or publishes. A failure posts a macOS notification, and so does the result for a new torlink ("ready for a Downlink release", "needs a manual rebase", or which tests fail), once per version, result and repo commit; the log is `~/Library/Logs/Downlink/upstream-watch.log`. To schedule it, copy the script out of `~/Documents` (launchd jobs can't read that folder without Full Disk Access), for example to `~/Library/Application Support/Downlink/`, and point a LaunchAgent with `StartCalendarInterval` at the copy.

## Credits and licence

- [torlink](https://github.com/baairon/torlink) by [bairon](https://bairon.dev), MIT. The search sources, the download engine and the `serve` API all come from it.
- [Node.js](https://nodejs.org) and npm, bundled unchanged.
- Every package inside the app is listed with its licence in `THIRD_PARTY_NOTICES.txt` (Settings > Acknowledgements).
- Downlink's own code is MIT; see `LICENSE`.
