# Torlink for Mac

A native SwiftUI front end for the installed `torlnk` CLI. The design and its decisions are in [docs/plan.md](docs/plan.md); the window follows [docs/ui-transmission-plan.md](docs/ui-transmission-plan.md).

## The window

One Transmission-style list holds every transfer, downloading or finished, with a filter bar above it (⌥⌘F filters by name) and a status bar below with the global rates. View > Compact View (⌘T) switches to one-line rows. Find Torrents (⌘F) opens search in its own window, and the Transfer Inspector (⌥⌘I) floats beside the list and follows the selection. Closing the main window quits, even with those windows open. The Dock icon shows the current download and upload rates unless that is turned off in Settings.

Sharing stays off by default: Resume and Resume All only restart paused or failed downloads, and a finished item is shared only through its Share button or menu item.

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
- `TORLINK_MAC_STATE_DIR` and `TORLINK_MAC_DOWNLOAD_DIR` override both, for verification runs.

## Testing

`swift test` runs headless; it never opens a window and never touches `~/Downloads` or the app's real state.

- **Unit tests** cover the decoders (real `torlnk search` capture in `Tests/TorlinkKitTests/Fixtures`), `ToolLocator` on fake install trees, `SearchRunner` against `fake-torlnk.sh`, and the pure merger, transfer list, filter, sort, row text, action planning, poll policy, formatting, magnet and locator logic.
- **Engine tests** start a real `torlnk serve` in temp dirs (no network: torlink only builds its torrent client on the first successful add). They skip themselves when torlnk isn't installed. Set `TORLINK_MAC_TEST_TORLNK=/path/to/torlnk` to run them against a different torlnk, say the newest npm release installed into a temp prefix; its node is found beside it or the usual way.
- **Network tier**, off by default: `TORLINK_NETWORK_TESTS=1 swift test --filter NetworkTierTests`. It does one live search and downloads part of Big Buck Bunny into a temp dir, then deletes it. It can raise the macOS firewall or local-network prompt, so run it only when you mean to.

After any test run, `pgrep -fl "torlnk.*serve|cli.cjs serve"` should print nothing.

## Keeping a fork current

`scripts/upstream-watch.sh <fork owner/repo>` merges upstream `main` into your fork (`gh repo sync`), refreshes a private clone of the fork in `~/Library/Caches/Torlink/upstream-watch`, installs the newest `torlnk` into a temp prefix and runs these tests against it. A failure posts a macOS notification; the log is `~/Library/Logs/Torlink/upstream-watch.log`. It runs locally, so the fork never needs GitHub Actions. To schedule it, copy the script out of `~/Documents` (launchd jobs can't read that folder without Full Disk Access), for example to `~/Library/Application Support/Torlink/`, and point a LaunchAgent with `StartCalendarInterval` at the copy.
