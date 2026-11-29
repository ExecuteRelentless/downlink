# Downlink for Mac: v1 plan

## Goal

A native SwiftUI window over the installed `torlnk` CLI, for someone who does not want the terminal. It covers search, download, progress, open or reveal what finished, and stopping sharing. It lives entirely in `mac/` and changes no upstream file except a short README section.

## Decisions

### D1. App-owned state dir; never share with the TUI

- **No lock exists.** `startRuntime` (`src/daemon/runtime.ts`) loads `queue.json`, `history.json` and `seeds.json` and starts engines with no cross-process check.
- **The handoff socket does not help.** Only the TUI calls `claim()` (`src/cli/handoff.ts`); `serve` neither listens on nor probes `handoff.sock`.
- **Two engines on one state dir would corrupt it.** Both would restore the same queue, write the same files, seed twice, and overwrite each other's JSON (atomic rename, last writer wins).
- **Decision.** Set `TORLINK_STATE_DIR=~/Library/Application Support/<bundle-id>/engine`. torlnk creates `engine/data/` and `engine/config/` beneath it.
- **Do not name the folder "Downlink".** The CLI default is `~/Library/Application Support/torlink`, and APFS is case-insensitive, so the two would collide.
- **Debug gets separate state** for free, because its bundle id differs.
- **Consequence to state in the README.** The app's list and the terminal's list are separate. A running TUI or a user's own `serve` on 9161 is left alone.
- **Residual risk.** The same torrent added in both, into the same folder, means two writers on the same files. Low probability; listed under Risks.
- **App single instance.** Set `LSMultipleInstancesProhibited=true`.

### D2. Engine lifecycle

**Spawn.** Use `Process` with `/bin/sh -c <wrapper> sh <torlnk> serve --host 127.0.0.1 --port <p> --to <dir>`.

- **Port.** Bind a socket to port 0 in Swift, read the port, close it, and pass it. `--port 0` falls back to 9161 (`parsePort`), so it cannot be used. If the process exits before becoming healthy, retry with a new port, up to 3 times.
- **Token.** 32 random bytes as hex, passed in the `TORLINK_API_TOKEN` environment variable so it is not visible in `ps`.
- **Environment.**
  - `PATH=<dir of torlnk>:<dir of node>:/usr/bin:/bin`, because the script's shebang is `#!/usr/bin/env node`.
  - `HOME`, `TMPDIR`, `TORLINK_STATE_DIR`.
  - `TORLINK_NO_WEBRTC=1`. This avoids node-datachannel's idle core burn (upstream issue #119) and needs Node 22.15 or later.
- **Readiness.** Poll `GET /health` every 150 ms for up to 15 s; fail early if the process exits.
- **Output.** stdout goes to `/dev/null`. `serve` logs every request, and Node's pipe writes are synchronous on macOS, so an undrained pipe would stall the engine. stderr is drained continuously into a 100-line ring buffer for the error screen.

**Wrapper.** I verified this with `sleep` as the child: closing stdin kills the child within a second, and the child's own exit code propagates.

```
exec 3<&0; "$@" </dev/null & child=$!; echo $child > "$DOWNLINK_PIDFILE"; (cat <&3 >/dev/null; kill -TERM $child 2>/dev/null) & wd=$!; wait $child; code=$?; kill $wd 2>/dev/null; exit $code
```

The `echo` to the pidfile is the one addition I did not run. The app holds the write end of the stdin pipe. If the app dies for any reason, including SIGKILL, the pipe closes and the engine gets SIGTERM.

**Quit.**
- Closing the pipe sends SIGTERM to `serve`.
- `serve` runs `queue.suspend()`, which flushes state synchronously, then calls `process.exit(0)` (`src/index.tsx`).
- Active downloads stay `downloading` in `queue.json` and resume on next launch.
- Seeds marked `seeding` resume seeding on next launch, after re-verifying their files.
- The app replies `.terminateLater`, waits up to 3 s, then sends SIGKILL.

**Orphans.** At launch, read `engine.pid`. If that pid is alive and `ps -o command= -p` contains both `serve` and `torlnk` or `cli.cjs`, send TERM, wait 3 s, then KILL, before starting a new engine.

**Unclean start.** If the previous engine died within 4 s of boot, torlnk restores everything paused and prints `recovered from a crashed start` on stderr (`bootguard.ts`). Detect that line and show a banner.

**Unexpected exit while running.** Restart once automatically. If it fails again, show an error state with the stderr tail and a Restart button.

**Window close = quit.** Set `applicationShouldTerminateAfterLastWindowClosed` to true. Hidden seeding with no window is the thing to avoid for this user. If downloads are active, confirm with: "Quit Downlink? Downloads pause and pick up next time. Sharing stops while Downlink is closed."

### D3. Finding finished files: read the app-owned state files

- **The API has no path.** `/downloads` omits `dir`.
- **`history.json` has it.** `<state>/data/history.json` holds `{id, name, sizeBytes, magnet, dir, completedAt}` and is written atomically.
- **The path is exact on macOS.** webtorrent 3.0.21 writes each file to `path.join(dir, file.path)`, and parse-torrent builds `file.path` as `path.join("/", name, ...parts).slice(1)` with no character sanitising. So the item lives at `dir/<name>`: a file for single-file torrents, a folder otherwise.
- **torlink uses the same rule.** `deleteSeedData` deletes `dir/basename(name)`.
- **Resolution steps.**
  1. Normalise `name` the way `path.join` does: drop empty and `.` segments and resolve `..`.
  2. Require the result to stay inside `dir`.
  3. Check that it exists.
  4. Fall back to revealing `dir`.
- **Why not `torlnk files`.** It is a second process, lists a single root, and has no id-to-path mapping.
- **Why not parse the cached `.torrent`.** It needs a bencode parser for no gain on macOS.
- **Superseded in part:** fs-chunk-store strips reserved characters from file names, and drives need exact file sizes, so the app now reads the cached `.torrent` after all. See [drives-plan.md](drives-plan.md) (Findings: Filenames; D10).
- **Risk.** The state files are an internal, unversioned format. Decode every field as optional, degrade to "open downloads folder", and let the integration test catch drift.

### D4. Size, ETA, failure text and upload rate come from the app

- **Size.** Read `totalBytes` from `queue.json`, which is persisted when metadata arrives. Fall back to the search result's `sizeBytes`, remembered by lowercase info hash.
- **ETA.** `(100 - progress)/100 * total / speed`, shown only when both are above zero. The TUI's ETA is webtorrent's `timeRemaining`, which the API does not expose.
- **Failure text.** Read `error` from `queue.json`.
- **Retry.** There is no retry action, and re-adding a failed id returns `duplicate`. Retry is `control remove` followed by `add` with the magnet from `queue.json`.
- **Upload rate.** `seeds[].uploaded` is session bytes with no rate. Derive the rate from the difference between polls.
- **`uploaded` resets on restart.** Label it "this session".

### D5. Seeding

- **Default.** On, as in torlink. It is always visible in a footer, with "Stop all".
- **Setting.** "Keep sharing after a download finishes".
- **When off.**
  - Every `/add` carries `"seedTime":"1s"`.
  - In-flight downloads get `control seed-time` with `"1s"`.
  - The reaper stops each seed within about 30 s of finishing (`DEFAULT_CHECK_MS`). Say "within about 30 seconds" in the UI.
- **When turned back on.** In-flight downloads get `seed-time` with `""`, which clears the limit.
- **Manual "Share" on a finished item.** Send `seed-time` with `seedTime: 0` (never stop) first, then `start-seed`. Otherwise the reaper stops it again.
- **Why per-torrent.** It needs no engine restart, unlike the daemon-wide `--seed-time`.

### D6. Search

- **Runs on Return only.** Spawn `torlnk search <q> [--category c] --timeout 20s`.
- **Reading output.** Drain stdout and stderr concurrently; the document can exceed the pipe buffer.
- **Exit code 1** still prints a valid document; it means every source failed.
- **Cancellation.** A new query sends SIGTERM to the old process, and a generation token discards late output.
- **Magnets in the search field.** If the text is a magnet or a 40-hex hash, add it instead of searching.

### D7. Tool discovery

- **Order.**
  1. A saved override path.
  2. Fixed directories: `/opt/homebrew/bin`, `/usr/local/bin`, `~/.volta/bin`, `~/.npm-global/bin`, `~/.local/bin`, `~/.nvm/versions/node/*/bin` (newest first), `~/Library/Application Support/fnm/node-versions/*/installation/bin`, `~/.asdf/shims`, `~/.local/share/mise/shims`, `~/.nix-profile/bin`.
  3. `$SHELL -l -c 'command -v torlnk; command -v node'`, with a 3 s timeout.
- **Node.** Prefer the `node` beside `torlnk`.
- **Validation.** `node --version` must be 22 or later. `torlnk --version` prints `torlink vX.Y.Z` and must be 1.11.1 or later, the version this was verified against.
- **Results.** `.ready`, `.nodeMissing`, `.nodeTooOld`, `.torlnkMissing`, `.torlnkTooOld`.

### D8. Build, target and signing

- **SwiftPM only.** One `mac/Package.swift`. `mac/scripts/build-app.sh [debug|release]` assembles the `.app` and ad-hoc signs it. A contributor needs only Xcode's toolchain; no generated project, no XcodeGen. Opening `Package.swift` in Xcode works for editing.
- **Target: macOS 15.** The APIs used (`@Observable`, `ContentUnavailableView`, `Table`) exist on 14, but only 27 is testable here, and 15 limits the untested range. Swift 6 language mode.
- **Debug identity.** Name "Downlink (Debug)", bundle id `<id>.debug`.
- **No App Sandbox.** The app must exec the user's node.
- **Info.plist.** `LSMinimumSystemVersion` 15.0, `LSMultipleInstancesProhibited`, and `NSLocalNetworkUsageDescription` ("Finds peers on your local network"; webtorrent uses LSD and UPnP).
- **Public release.** Developer ID, hardened runtime and notarisation are out of scope.

### D9. Polling and idle CPU

- **1 s** while anything is `downloading` or `queued`.
- **5 s** while only seeding, or while the window is hidden.
- **Stopped** when nothing is active.
- **Always** poll once after each user action and when the window reappears.
- **No indeterminate spinners** outside the bounded search.

## Architecture

```
mac/
  Package.swift            tools 6.0, .macOS(.v15); DownlinkKit (lib), Downlink (exe), DownlinkKitTests
  Sources/DownlinkKit/
    Models/SearchDocument.swift   SearchDocument, SourceOutcome, SearchResult (added: Double?, source: String)
    Models/Snapshot.swift         Snapshot, DownloadDTO (progress 0...100), SeedDTO, NetworkDTO; unknown status -> .unknown
    Models/StateFiles.swift       QueueFileItem, HistoryFileItem (all optional but id); StateFileReader (reload on mtime change)
    Models/Sources.swift          label table; healthUnknown = [fitgirl, subsplease]
    ToolLocator.swift             locate(home:extraDirs:shellProbe:) -> ToolStatus
    ProcessRunner.swift           run to completion, concurrent drain, cancel
    SearchRunner.swift            actor; search(query:category:) async throws -> SearchDocument
    EngineProcess.swift           actor; start(config) -> Endpoint{port, token}; stop(); events (exited, recoveredPaused)
    DownlinkAPI.swift              health, downloads, add(magnet:seedTime:), add(torrent:seedTime:), control(id:action:), setSeedTime
    TransferMerger.swift          pure: (Snapshot, queue, history, knownSizes, prevUploaded, dt) -> [DownloadRow], [FinishedRow]
    FinishedItemLocator.swift     resolve(dir:name:) -> .file | .folder(primaryMedia:) | .missing
    PollPolicy.swift              pure: interval(snapshot, windowVisible) -> Duration?
    Format.swift                  bytes, speed, eta, relative age, counts (mirror src/util/format.ts)
    MagnetInput.swift             isMagnetOrHash, infoHash(from:)
    AppModel.swift                @MainActor @Observable; owns everything above; the views' only dependency
    Settings.swift                UserDefaults: downloadDir, keepSharing, torlnkOverride
  Sources/DownlinkApp/             DownlinkApp.swift, AppDelegate.swift, RootView, SearchView, DownloadsView,
                                  FinishedView, SetupView, SettingsView, FooterBar, ProgressBar, AddMagnetSheet
  Tests/DownlinkKitTests/Fixtures/ search-ok.json, search-all-failed.json, downloads.json, queue.json,
                                  history.json, fake-torlnk.sh
  Support/Info.plist.template, AppIcon.icns
  scripts/build-app.sh, scripts/make-icon.swift
  docs/plan.md, README.md, .gitignore (.build/, build/)
```

- **`AppModel` lives in the Kit.** `Observation` needs no SwiftUI, so the views stay thin and everything is testable.
- **Verification overrides.** The environment variables `DOWNLINK_STATE_DIR` and `DOWNLINK_DOWNLOAD_DIR` let verification runs avoid `~/Downloads`.

## UI spec

> Superseded by [ui-transmission-plan.md](ui-transmission-plan.md): one Transmission-style transfer list, a Find Torrents window and a Transfer Inspector replace the sidebar window below.

**Window.** `NavigationSplitView`, minimum 860x560. The sidebar has Search, Downloads (count badge) and Finished. Settings is the standard ⌘, scene.

**Footer bar** (always visible, `.bar` material).
- Left: `arrow.up.circle.fill` with "Sharing 2 items · 140 KB/s" and a "Stop All" button, or "Not sharing".
- Right, in secondary text: "People you download from can see your IP address." An info popover adds: "A VPN hides it. torlink can bind to a VPN interface from the terminal (`torlnk --interface`); this app doesn't set that up."

**Search.**
- A large field, plus a segmented picker: All, Movies, TV, Anime, Games.
- A `Table` with columns Name, Size, Seeds/Leechers, Source, Age and a Download button. Columns are sortable; the default is torlink's order.
- Show "–" for seeds when the source is `fitgirl` or `subsplease` and the count is 0, because those feeds report no swarm health.
- The Download button becomes "Added" (checkmark) once the id is known to the engine.
- Status line: "13 results · 7 of 8 sources answered". A popover lists each source with its error.
- States:
  - Empty: `ContentUnavailableView`, "Search movies, TV, anime and games".
  - Searching: a small spinner and a Cancel button.
  - No results.
  - All sources failed: "Couldn't reach any source", with Retry.

**Downloads.**
- Each row has name, progress bar, "42% of 1.2 GB · 3.1 MB/s · 11 peers · 4m left", and Pause/Resume.
- The row menu has Remove and "Remove and Delete Files…", which shows a destructive confirmation.
- Status text:
  - `queued`: "Waiting".
  - Progress 0 with 0 peers: "Finding peers…" as static text.
  - `paused`.
  - `failed`: the error text, with Retry.
- Empty state, plus the recovered-paused banner.

**Finished.**
- Each row has name, size, and "Sharing · 3 peers · 12 MB sent this session" in the accent colour, or "Not sharing".
- Buttons: Open, Show in Finder, and a Stop Sharing / Share toggle.
- The menu has "Remove from List" (keeps files) and "Delete Files…".
- `missing` shows "Files not found" and disables Open.
- Open runs the file directly. For a folder it opens the largest media file if there is one, otherwise the folder.

**Add.**
- Toolbar "+" and ⌘V open a sheet prefilled from the clipboard when it holds a magnet.
- Dropping a `.torrent` anywhere on the window posts it as base64. Reject files over 700 KB, because the body cap is 1 MB.
- A `duplicate` outcome shows "Already in your list".

**Setup (not installed).** One calm screen per `ToolStatus`, with copyable commands (`brew install node` or nodejs.org; `npm i -g torlnk`), plus "Check Again" and "Locate Manually…".

**Engine failed.** Message, stderr tail in a disclosure, and Restart.

**Settings.**
- Downloads folder, with Choose…. Changing it restarts the engine, and existing items keep their own folder.
- "Keep sharing after a download finishes", with a caption on the roughly 30 s delay.

**Motion.**
- The progress fill animates between integer percent steps (`.easeOut(0.35)`).
- On completion the bar fills, crossfades to a checkmark, and the row leaves.
- With Reduce Motion, both are instant.
- No other animation.

## Seams and tests

Swift Testing, run with `swift test`: headless, no windows.

| Seam | Catches | Misses |
|---|---|---|
| Decoders with real fixtures | shape drift, fractional `added`, null fields, unknown statuses | new upstream fields' meaning |
| `ToolLocator` on a temp dir tree with fake executables | search order, nvm version sort, version gates | exotic shell setups |
| `SearchRunner` against `fake-torlnk.sh` (process-boundary fake: big output, slow, exit 1) | pipe deadlock, cancel kills the process, exit 1 with a document | real source behaviour |
| `EngineProcess` and `DownlinkAPI` against real `torlnk serve`, temp state and download dirs, auto-skipped if not installed, no network (the client is created lazily on first add) | health, 401 without token, 400 bad magnet, 404 control, clean stop, watchdog (close the pipe, pid gone), orphan sweep, port retry | transfer behaviour |
| `TransferMerger`, `PollPolicy`, `Format` as pure tests | ETA maths, upload-rate delta, 0..100 scaling, back-off rules | — |
| `FinishedItemLocator` on temp dirs | single file, folder, `..` in the name, missing | non-macOS sanitising |
| `AppModel` end to end, gated by `DOWNLINK_NETWORK_TESTS=1` | add Big Buck Bunny (`a9df29de659e590a8ad3cb084407be38ec2ce4f2`), progress rises, pause/resume, `queue.json` gives size, delete removes files; one live search | completion of a full download (too slow), view layout |

- **No UI tests.**
- **Tests never touch `~/Downloads`** or the real state dir.
- **The network tier runs only on request.** It can raise the macOS firewall or local-network dialog.

## Vertical slices

1. **Skeleton.**
   - Build: package, build script, empty window.
   - Red test: a trivial Kit test.
   - Verify: `swift test`; `build-app.sh debug`; `plutil -p` shows "Downlink (Debug)" and the `.debug` id; `codesign -dv`. Do not launch.
2. **Search.**
   - Build: fixtures (capture one real `torlnk search` output), decoders, `ToolLocator`, `SearchRunner`, `SearchView`.
   - Red tests: decode, locator, cancel.
   - Verify: `swift test`; owner clicks through a search.
3. **Engine.**
   - Build: `EngineProcess`, health, stop, watchdog, orphan sweep, `SetupView`, failed state.
   - Red tests: the lifecycle tests.
   - Verify: after the tests, `pgrep -f "torlnk.*serve"` is empty.
4. **Download.**
   - Build: `DownlinkAPI` add, downloads and control; `StateFileReader`; `TransferMerger`; `PollPolicy`; `DownloadsView`; the Download button.
   - Red tests: merger and policy tests, API error tests.
   - Verify: the gated network test; owner downloads one item.
5. **Finished.**
   - Build: `FinishedItemLocator`, `FinishedView`, sharing controls, footer, the keep-sharing setting.
   - Red tests: locator tests, and a seed-time request test against the real engine (a 400 on a bad value).
   - Verify: owner opens and reveals a finished item.
6. **Add and polish.**
   - Build: magnet sheet, `.torrent` drop, settings folder, quit confirmation, motion, VoiceOver labels, icon, README section.
   - Red tests: `MagnetInput` tests.
   - Verify: `build-app.sh release`; `open -g` only if a launch is needed.

## Risks

- **State-file format changes upstream.** It is tolerantly decoded and caught by the integration test.
- **macOS prompts.** Downloads-folder access, local network and firewall prompts appear on first real use. Ad-hoc signing re-prompts after each rebuild, because the grant is tied to the build's code hash.
- **Same torrent in the TUI and the app,** in the same folder.
- **Version drift.** A torlnk upgrade can change the API, so the minimum version is gated.
- **Old Node.** Below 22.15, WebRTC stays on and can burn idle CPU.
- **Port race** between probing and binding. Mitigated by the retry.
- **Shim managers.** asdf and mise shims need a PATH the app may not reproduce. The shell probe and manual locate cover this.
- **Coarse progress.** It moves in whole-percent steps, so large files look stalled; the speed text compensates.

## Out of scope

- VPN or interface UI.
- Menu-bar or background mode.
- Notifications and Dock badge.
- `magnet:` URL handler and `.torrent` file association.
- Streaming and playback inside the app.
- Per-file selection.
- Custom trackers.
- Speed limits (not supported by `serve`).
- Creating torrents.
- Bundling node or torlnk.
- Auto-update.
- Developer ID signing and notarisation.
- Sharing state with the TUI.
- Localisation.
- UI tests.

## Owner decisions (2026-11-28)

These override anything above that disagrees.

- **Seams:** approved as listed in "Seams and tests". No UI tests. The network tier (`DOWNLINK_NETWORK_TESTS=1`) runs only when the owner asks.
- **Sharing after finish: OFF by default.** The "Keep sharing after a download finishes" setting defaults to false, so every `/add` carries `"seedTime":"1s"` unless the user turns it on. A finished item can still be shared manually (D5's `seedTime: 0` then `start-seed`).
- **Closing the window quits** (D2). Downloads pause and resume next launch; nothing uploads while closed. Confirm before quitting if downloads are active.
- **Default download folder:** `~/Downloads/Downlink`.
- **Bundle id:** `com.executerelentless.downlink` (Debug: `.debug`). App name "Downlink", Debug "Downlink (Debug)".
- **The app's list is separate from the terminal `torlnk` list** (D1). Say so in the README.
