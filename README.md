# Torlink for Mac

A native SwiftUI front end for the installed `torlnk` CLI. The design and its decisions are in [docs/plan.md](docs/plan.md).

## Build

Needs Xcode's Swift toolchain (Swift 6), nothing else. There is no Xcode project; open `Package.swift` in Xcode to edit.

```sh
swift test                     # see Testing below
scripts/build-app.sh debug     # build/Torlink (Debug).app, bundle id com.executerelentless.torlink.debug
scripts/build-app.sh release   # build/Torlink.app, bundle id com.executerelentless.torlink
swift scripts/make-icon.swift  # redraws Support/AppIcon.icns
```

Both bundles are ad-hoc signed, so macOS asks again for Downloads-folder and local-network access after each rebuild. The Debug build keeps its state apart from the release build because the bundle id differs.

## Where things live

- Engine state: `~/Library/Application Support/<bundle id>/engine` (passed to torlnk as `TORLINK_STATE_DIR`), plus `engine.pid` beside it. Never torlink's own `~/Library/Application Support/torlink`.
- Downloads: `~/Downloads/torlink` unless changed in Settings.
- `TORLINK_MAC_STATE_DIR` and `TORLINK_MAC_DOWNLOAD_DIR` override both, for verification runs.

## Testing

`swift test` runs headless; it never opens a window and never touches `~/Downloads` or the app's real state.

- **Unit tests** cover the decoders (real `torlnk search` capture in `Tests/TorlinkKitTests/Fixtures`), `ToolLocator` on fake install trees, `SearchRunner` against `fake-torlnk.sh`, and the pure merger, poll policy, formatting, magnet and locator logic.
- **Engine tests** start a real `torlnk serve` in temp dirs (no network: torlink only builds its torrent client on the first successful add). They skip themselves when torlnk isn't installed. Set `TORLINK_MAC_TEST_TORLNK=/path/to/torlnk` to run them against a different torlnk, say the newest npm release installed into a temp prefix; its node is found beside it or the usual way.
- **Network tier**, off by default: `TORLINK_NETWORK_TESTS=1 swift test --filter NetworkTierTests`. It does one live search and downloads part of Big Buck Bunny into a temp dir, then deletes it. It can raise the macOS firewall or local-network prompt, so run it only when you mean to.

After any test run, `pgrep -fl "torlnk.*serve|cli.cjs serve"` should print nothing.
