# Drives plan: removable, network and online destinations

## Goal

Let the owner download to any folder Finder shows: the internal disk, USB/SD/external drives, NAS shares, and online drives (iCloud Drive, Google Drive, OneDrive, Dropbox, CloudMounter and other File Provider drives).

Add a per-download "Download to" choice next to the default folder in Settings. Check space and format before and during a download, and handle a drive that goes away and comes back.

No change to torlink's source. All logic lands in `DownlinkKit` as pure functions plus thin glue in `AppModel`; views follow the Transmission-style UI in `ui-transmission-plan.md`. Names below use the current `Downlink*` names; the Downlink rename pass handles the rest. User-facing strings use `AppInfo.name`.

## Constraints for the builder

- Skills: `karpathy-guidelines`; `tdd` (red first, only at the seams named below); `impeccable` for the views; `code-review` at the end.
- Never launch the app. Use `swift build` and `swift test` only.
- Run `scripts/build-app.sh` only at the end, and only if `pgrep -f 'Downlink \(Debug\)\.app/Contents/MacOS/Downlink'` prints nothing.
- No lldb. No UI tests. No network tests.
- Modify nothing outside `mac/`.
- Do not create disk images or mount anything. Tests never touch `~/Downloads`, `/Volumes`, `~/Library/CloudStorage` or iCloud; they use temp dirs with an injected home.
- This lands after the Transmission redesign. Read the then-current `TransferActions`, `TransferText`, `TransferRow` and `MainWindowState` before starting and adapt names.

## Findings from source

Verified against `src/` and the installed torlnk 1.11.1 (webtorrent 3.0.21, fs-chunk-store 5.0.1).

### No per-download folder; an engine restart is the only mechanism

- `POST /add` (`src/daemon/serve.ts`) calls `addInput(runtime, magnet, {seedTimeMs})`. `addInput` (`src/daemon/runtime.ts`) passes `runtime.downloadDir` to `queue.add`, and that value is fixed at `startRuntime` from `--to`.
- No request field, control action or config reload changes it. A symlink as `--to` does not help: the symlink path itself is persisted as each item's `dir`, so retargeting it would redirect existing items.
- Each `QueueItem` and `HistoryItem` persists its own `dir`. `restore()` and `startSeeding()` use the item's `dir`, never `--to`. So `--to` only affects adds made after the restart.
- The app's Retry (remove, then add) lands the item in the current `--to`, not its old folder. Retry must go through the same destination funnel as every other add.

### What a restart costs (the "blip")

Not measured (read-only planning); slice 2 measures stop-to-healthy time.

- **Stop.** SIGTERM runs `queue.suspend()`: a synchronous flush of `queue.json`, `history.json` and `seeds.json`, boot marker disarmed, exit 0. Downloading items stay `downloading`.
- **Start.** Node boot plus the `/health` wait. A new port and token mean in-flight API calls from the old engine fail.
- **In-flight downloads re-hash their data.** `startEngine` prefers the cached `.torrent` (`data/torrents/<id>.torrent`). torlink passes no `fileModtimes` or bitfield, so webtorrent runs `_verifyPiecesUsingHash(this.pieces)`: every piece of every file already on disk is read and SHA-1 hashed before the torrent trades again.
  - Cost grows with bytes on disk: seconds for a small item on SSD, minutes for tens of GB on a USB disk or NAS.
  - During the check the API reports 0 peers and 0 speed.
- **Items without metadata yet** restart the metadata fetch.
- **Seeds marked `seeding`** are re-added and fully re-verified. Seeds already stopped by the reaper (the default, since sharing is off) are not touched.
- **All peer connections drop**; DHT and tracker discovery start again. Session `uploaded` counters reset.
- **Safe-mode risk.** If the engine is SIGKILLed (the 3 s fallback) within 4 s of boot, `boot.marker` survives and the next boot restores everything paused. Restarts must be serialised and coalesced.

Consequence: restarts are correct but not cheap, so the design minimises them (D2).

### mkdir and a missing mount

- `addInput` runs `fs.mkdir(downloadDir, {recursive:true}).catch(() => {})`, so errors are swallowed.
- fs-chunk-store then runs `mkdir(dirname(file.path), {recursive:true})` on first open. A failure becomes a torrent error, `onError` fires, and the item becomes `failed` with Node's text (for example `EACCES: permission denied, mkdir '/Volumes/X'`).
- `/Volumes` is `drwxr-xr-x root wheel` on this Mac (`ls -ld /Volumes`). The engine cannot recreate `/Volumes/X` when X is unmounted, so the item fails with EACCES and no ghost folder fills the boot disk.
- This protection does not hold for mount points outside `/Volumes` (a share mounted on a user-owned folder). There the engine would silently write to the boot disk. Pausing before spawn is therefore required.
- A `failed` item cannot be paused or resumed over the API; only remove-and-add recovers it. A `paused` item keeps its `dir` and cached `.torrent`, so resume is cheap. Pre-pausing is the better state.

### Persist format

- `queue.json`, `history.json` and `seeds.json` live in `<state>/data/`. Each is a JSON array, pretty-printed with two spaces, written to a tmp file and renamed.
- `loadQueue` keeps any object with string `id` and `magnet`. `reconcileQueue` keeps `paused` as `paused`. Editing `status` to `"paused"` while the engine is stopped is safe; unknown fields must be preserved.
- `queue.json` also carries `totalBytes` and `files` (file count) once metadata arrives.
- `seeds.json` is `[{id, status: "seeding" | "paused"}]`.
- The orphan sweep runs inside `EngineProcess.start()`. Any state-file edit must happen after a sweep and before spawn.

### Filenames

- fs-chunk-store strips `< > : " / \ | ? *` and control characters from each file's basename. Directory components, including the torrent's root folder name, are not sanitised.
- **Existing bug.** `plan.md` D3 and `FinishedItemLocator` assume no sanitising. A single-file torrent named `Movie: Part 2.mkv` is on disk as `Movie Part 2.mkv` and shows "Files not found". Fixed in slice 1.
- A folder name with reserved characters is passed to the filesystem as is. SMB on macOS maps such characters; FAT and exFAT behaviour is unverified and may fail with EINVAL. This is a warning, not a refusal.

### remove, history and playlists

- `control remove` forgets the item everywhere (queue, seed, history, cached `.torrent`) and leaves files alone.
- `control delete` also deletes `dir/basename(name)`.
- `start-seed` on an item whose files are gone begins re-downloading until stray detection flags it missing. Moved items must never be offered Share.
- `playlist.m3u` files are written only inside the torrent's own folder, so they move with it.

### Completion

`complete()` records history and immediately keeps the torrent seeding with open file handles. With `seedTime: "1s"` the reaper stops it within 30 s; `stop-seed` stops it at once.

### TCC

The engine is a child of the app, so macOS attributes its file access to the app. Whether an `NSOpenPanel` choice also covers the child is not certain. The design does not depend on it (D8).

## Decisions

**D1. Destination model.**
- Settings keeps one default folder.
- Every add path can carry a destination: Find Torrents Download menu, Open panel, Open Address sheet. Omitted means the default.
- The five most recent non-default destinations are kept in `Settings.recentDestinations`.
- `.torrent` drops on the window and ⌘V use the default.

**D2. One funnel, sticky engine folder, lazy restart.**
- Every add, including Retry, goes through `AppModel.add(_:to:)`. It runs serially:
  1. Inspect the destination.
  2. Run pre-add checks.
  3. Plan the write (direct or staged).
  4. Probe for write access.
  5. Restart the engine with a new `--to` only if the engine folder differs from the current one.
  6. Call `/add`.
  7. Record the item in the app's ledger.
- The engine keeps its last `--to` until an add needs another.
- `setDownloadDir` no longer restarts the engine.
- All online destinations share one staging folder, so switching between them never restarts.
- After an app-initiated restart, a downloading row with progress above 0 and 0 peers shows "Checking downloaded data…" instead of "Stalled", until peers appear or 10 minutes pass.

**D3. App-owned ledger.** `<stateRoot>/destinations.json`, beside `engine/`, keyed by info hash. Each entry holds:
- `requestedDir` and `engineDir`.
- `kind` and `driveName`.
- `volume`: `{uuid?, remountURL?, name, mountPath}`.
- `hold?`: `disconnected`, `ejecting`, `noSpace(need, free)` or `fileTooLarge(name?, size)`.
- `wasSharing`.
- `relocation?`: `pending`, `moving(target)`, `moved(path)` or `failed(message)`.
- `checked`.

Written atomically. Entries are deleted only by the app's own Remove and Delete actions. Items without an entry (added before this feature) are treated as direct, with volume inferred from the path.

**D4. Online drives are staged.**
- The engine downloads into `<stateRoot>/Staging`.
- Staged adds always carry `seedTime: "1s"`, whatever the keep-sharing setting.
- When the item finishes, the app sends `stop-seed` and waits for a poll showing it is not seeding. It then moves `Staging/<item>` into the chosen folder off the main actor, using `FileManager.moveItem` with Finder-style collision names (`Name 2`, `Name 2.mkv`).
- The final path is recorded as `relocation.moved(path)`.
- The item stays in the engine's history. Its `dir` there is stale and is overridden by the ledger wherever the app locates files.
- Share is never offered for a moved item.
- "Remove and Delete Files" on a moved item is engine `remove` plus `FileManager.trashItem` on the final path.

**D5. Volume identity** is `volumeUUIDString`, else `volumeURLForRemounting` (network shares), else the volume name. `volumeIdentifier` is per-session and is not stored.

**D6. Disconnects.**
- **`willUnmount`:** pause active items on that volume and stop its seeds, with hold `ejecting`, so Finder's eject can succeed. If the volume is still mounted 15 s later, resume them.
- **`didUnmount`:** pause what is still active with hold `disconnected`. Items the engine already failed are tagged `disconnected` too.
- **`didMount` with a matching identity:**
  - If the mount path changed ("X 1"), or tagged items are `failed`: stop the engine, rewrite the state files (rebase `dir` prefixes; set `failed` to `paused` and drop `error`), then start it.
  - Then `resume` every held id and `start-seed` those with `wasSharing`.
- A user Resume clears a hold.

**D7. Launch repair, before every spawn.** After the orphan sweep:
1. Scan mounted volumes.
2. Rewrite the state files: rebase moved mount paths; set `downloading` and `queued` items on unmounted volumes to `paused`; set their `seeds.json` records to `paused`.
3. Record the holds in the ledger.
4. Resolve `--to`: the last engine folder if its volume is mounted; else the default if mounted; else the built-in `environment.defaultDownloadDir`, with a notice.

The same code runs on automatic restarts.

**D8. Permissions.**
- Right after a destination is chosen, the app process creates the folder and writes then deletes `.write-test-<uuid>`. Any macOS prompt appears at that moment, names the app, and is expected to cover the engine. If it does not, the engine's first write prompts once.
- For online folders the probe is create-directory plus list-contents only.
- A failed probe refuses the add (copy in the UI spec).
- An engine error containing `EPERM` or `EACCES` is translated to the same message, with Retry.
- README note: ad-hoc builds re-prompt after each rebuild.

**D9. Checks.**
- Refuse: read-only volume; known size exceeds free space; a known single file exceeds the volume's maximum file size.
- Warn, with "Download Anyway": reserved characters in the name on FAT or exFAT; free space unknown.
- When `queue.json` gains `totalBytes`, the app parses the cached `.torrent` and re-checks with exact per-file sizes and names. On failure it pauses the item with a hold.
- Headroom is 200 MB. Other active downloads' remaining bytes on the same volume count as reserved.

**D10. Small bencode reader.** `plan.md` D3 avoided one. It is now justified: exact file sizes for the FAT32 check, exact names, and exact checks before adding an opened `.torrent`. About 60 lines, read-only, no hashing.

**D11. Existence checks leave the main actor.** `exists()` runs `stat` for every finished row on each poll. A hung SMB mount would freeze the UI. Checks move to a background task with a per-id cache: 10 s for network kinds, and skipped entirely while a volume is disconnected.

## Destination kinds

Classification order: online, network, external, internal.

| Kind | Detection | Write strategy | Checks | When it disappears |
|---|---|---|---|---|
| Internal | None of the below (nil values count as internal) | Direct | Space | n/a |
| External (USB, SD, Thunderbolt, disk image) | `volumeIsInternal == false`, or `volumeIsRemovable`, or `volumeIsEjectable` | Direct | Space; read-only (NTFS); max file size (`volumeMaximumFileSize`, else 4 GiB − 1 when `volumeTypeName` is `msdos`); name warning on `msdos` and `exfat` | Pause with hold; banner; resume on remount by identity; rebase if the path changed |
| Network (SMB, AFP, NFS, WebDAV) | `volumeIsLocal == false` | Direct | Space via `volumeAvailableCapacity`; unknown gives a warning; read-only | As external, with identity from `volumeURLForRemounting`. A stalled share shows as a normal engine error |
| Online (File Provider, iCloud) | Resolved path inside `<home>/Library/CloudStorage/<domain>/` or `<home>/Library/Mobile Documents/`, or `isUbiquitousItem` (covers Desktop and Documents in iCloud) | Staged, then moved; never shared | Space on the staging volume, and on the final volume if different. The `CloudStorage` root itself is refused | Not applicable while downloading. A failed move keeps the files in staging and offers Try Again |

Free space is `volumeAvailableCapacityForImportantUsage` when above 0, else `volumeAvailableCapacity`, else unknown.

Performance hints, shown as a caption in the picker only:
- Network: "Network drives are slower for downloads."
- FAT and exFAT: "This drive may pause at the start of large files while it reserves space." These formats have no sparse files.

## UI spec

Copy uses the drive's Finder name in curly quotes.

**Icons (SF Symbols).** Internal `internaldrive`; external `externaldrive`; network `network`; iCloud `icloud`; other online `cloud`.

**Online drive names.** `FileManager.displayName` of the domain folder. Fallback from the folder name: `GoogleDrive-…` gives "Google Drive"; `OneDrive-…` gives "OneDrive"; `Dropbox` and `Box` as is; anything else, the folder name. `com~apple~CloudDocs` gives "iCloud Drive".

### Settings

- The downloads folder row shows the icon, then `Movies on “Elements” · 412 GB free`, or `Downloads/Downlink · 212 GB free` for internal, then Choose….
- Caption by kind:
  - Default: "New downloads go here unless you pick another place. Items already in your list stay where they are."
  - Online: "Downloads are kept on this Mac until they finish, then moved to Google Drive. They aren't shared afterwards."
  - Not connected: "“Elements” isn't connected. New downloads go to Downloads/Downlink until it's back."
- "Clear Recent Folders" button.

### DestinationPicker

A shared pop-up-style `Menu` showing icon and name.

- Items: "Downloads folder (default)"; up to five recents (disconnected ones disabled, suffixed "not connected"); a divider; "Choose Folder…".
- "Choose Folder…" opens `NSOpenPanel` with `canChooseDirectories`, `canCreateDirectories`, and files off.
- A one-line caption below shows free space, the online note, or a hint.

### Where the picker appears

- **Find Torrents.** The Download button becomes `Menu(primaryAction:)`. A click downloads to the default; the menu lists the same items. After a non-default add, the row's "Added" tooltip names the place.
- **Open (⌘O).** The picker is the panel's `accessoryView`, expanded, labelled "Download to:".
- **Open Address sheet.** A "Download to:" row under the text field.

### Refusals and warnings

Alerts, or inline in the sheet.

- No space: "Not enough space on “Elements”. This download needs 12.4 GB and 3.1 GB is free."
- File too large: "“Elements” can't hold files larger than 4 GB. It's formatted as MS-DOS (FAT32). Choose another drive, or reformat it as ExFAT in Disk Utility."
- Read-only: "“Elements” is read-only. Macs can't write to Windows NTFS drives." The second sentence appears only for `ntfs`.
- Blocked: "macOS is blocking \(AppInfo.name) from this folder. Allow it in System Settings > Privacy & Security > Files and Folders." Button: "Open Privacy Settings" (`x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders`).
- Name warning: "Some file names may not work on “Elements” because they contain characters like : or ?." Buttons: "Download Anyway", "Cancel".
- Space unknown: "Couldn't tell how much space is free on “NAS”." Buttons: "Download Anyway", "Cancel".

### Row status line

Via `TransferText`; these override the normal text.

| Situation | Status | Compact |
|---|---|---|
| Hold: disconnected | `Paused – “Elements” isn't connected` | `Drive not connected` |
| Hold: ejecting | `Paused – safe to eject “Elements”` | `Paused` |
| Hold: no space | `Paused – not enough space on “Elements” (needs 12.4 GB, 3.1 GB free)` | `Not enough space` |
| Hold: file too large | `Paused – “Elements” can't hold files over 4 GB` | `File too large` |
| Finished, drive away | `On “Elements” – not connected` (grey bar; Open, Quick Look and Delete disabled; not counted as missing) | `Not connected` |
| Staged, finished, waiting or moving | `Moving to Google Drive…` | `Moving…` |
| Moved | `In Google Drive` | `In Google Drive` |
| Move failed | `Couldn't move to Google Drive – <reason>`; control button "Try Again" (`arrow.clockwise.circle.fill`) | `Move failed` |
| After a restart, verifying | `Checking downloaded data…` | `Checking…` |

Resuming a row held for space or file size re-runs the check. If it still fails, an alert offers:
- "Resume Anyway" (space only).
- "Download Somewhere Else…" (engine `delete`, then add via the picker).
- "Cancel".

### Other surfaces

- **Share on a moved item.** Hidden on the row; disabled in menus with the tooltip "Items in an online drive can't be shared from here."
- **Engine error text.** Translated by code:
  - ENOSPC: "The drive is full".
  - EFBIG: "A file is too large for this drive".
  - EROFS: "The drive is read-only".
  - EPERM or EACCES: the blocked message.
  - ENOENT, EIO or ENXIO on a non-internal volume: "The drive stopped responding".
  - Otherwise the raw text.
- **Inspector, General, "Where".** Icon plus `Elements ▸ Movies` (volume-relative), or `Google Drive ▸ Movies`. While staged: "Google Drive ▸ Movies (kept on this Mac until finished)". Reveal opens the item's actual current location.
- **Banner** (Banners area, one per drive, no dismiss, gone on remount): "“Elements” isn't connected. 2 downloads are paused and will carry on when it's back."
- **Eject help.**
  - Row context menu and Transfers menu: "Pause Downloads on “Elements”", shown when the selection is active on a non-internal volume.
  - Status-bar action menu: "Pause Downloads on Drive ▸".
  - Afterwards the notice reads "Paused 2 downloads on “Elements”. You can eject it now."
- **Fallback notice** at launch or add: "“Elements” isn't connected, so this download went to Downloads/Downlink." Shown only when the default was used implicitly. An explicit choice of a disconnected recent is disabled instead.

## DownlinkKit changes and seams

New files go in `Sources/DownlinkKit/Drives/`.

| Seam | What | Catches | Misses |
|---|---|---|---|
| `VolumeFacts` and `DestinationClassifier.classify(path:home:facts:) -> DestinationInfo` | `VolumeFacts` is a plain struct of the resource values named above. A thin `VolumeFacts.read(_ url:)` reads the nearest existing ancestor. The classifier is pure | Kind ordering; CloudStorage root vs domain; iCloud; `isUbiquitous` Documents; symlinked `~/Dropbox`; nil values; drive and online names. One adapter smoke test on a temp dir catches key typos | What real drives report (owner check) |
| `DestinationChecks.preAdd(info, facts: TorrentFacts, reserved:)` and `.postMetadata(...)` returning `[CheckResult]` | Space, read-only, max file size, name warning | Headroom maths; important-usage vs plain capacity; unknown capacity; exactly 4 GiB − 1; single vs multi-file; staged needing space on two volumes | Filesystem quirks beyond the table |
| `TorrentMetaReader.read(_ data:) -> TorrentFacts?` | Minimal bencode: name, files as `[(path, length)]`, total | Single-file and multi-file torrents; malformed input returns nil; no trust in lengths (overflow) | Exotic v2-only torrents (returns nil; checks fall back to totals) |
| `StagingPlanner.plan(info, staging:) -> WritePlan`; `.next(entry, rowState, seeding:) -> StagingStep` | Engine dir vs final dir; forced seed time; at completion: wait, stop sharing, move, done, retry | Never moving while seeding; the keep-sharing override; idempotence after relaunch (`moving` with source present or absent) | Real provider behaviour |
| `Relocator.move(_ item:, into:) throws -> URL` | Creates the folder; picks a collision name; moves | File and folder; `Name 2`, `Name 3`, extension kept; missing source; unwritable destination (chmod 555 temp dir). Same-volume temp dirs only | Cross-volume copy (delegated to `FileManager.moveItem`; not testable without mounting; owner check); partial data visible during a cross-volume copy |
| `VolumePlanner.launchPlan(items:ledger:mounted:)`, `.onUnmount(...)`, `.onMount(...)` returning pause, resume, rebase and repair sets | Pure volume-watcher logic | Identity match by UUID, not name; "X 1" rebase; only app-held ids resumed; user-paused items left alone; ledger-less items under `/Volumes/<gone>`; seeds | Notification delivery and timing |
| `StateFileEditor.apply(_ plan:, dataDir:)` | Rewrites `queue.json`, `history.json` and `seeds.json` with `JSONSerialization` (unknown keys kept); atomic; no write when nothing changes | Status edits; `error` dropped; prefix rebase only on a path-component boundary; a malformed file left untouched; a real round-trip through `StateFiles.decodeQueue` | torlink's future format changes (existing integration test) |
| `EngineDirResolver.resolve(last:default:fallback:mounted:)` | Picks `--to` and an optional notice | Never a missing mount; fallback order | none |
| `WriteProbe.check(_ dir:, cloud:)` | Create folder, write and delete a probe file (online: create and list only) | Unwritable temp dir; folder creation; nothing left behind | TCC itself |
| `DestinationLedger` | Codable store with atomic save | Round-trip; tolerant decode of unknown or missing fields; corrupt file gives an empty ledger without a crash | none |
| `PlacementDecorator.apply(rows, ledger, mounted) -> [TransferRow]`, plus `TransferText` cases and `EngineErrorText.plain(_:)` | Adds `placement` (drive name, kind, connected, hold, relocation, final path) to `TransferRow`, and every string in the table above | Each override; moved rows locating by final path; a disconnected finished row not marked missing; error-code mapping | Layout |
| `FinishedItemLocator` (extended) | Falls back to the basename with reserved characters stripped; `resolve(url:)` for moved items | The existing-bug case; dataless files still "exist" (plain `fileExists`) | none |
| `DownlinkAPI.add` (extended) | Returns `AddResult {outcome, infoHash?}` (serve already sends `infoHash` for `.torrent` adds) | Decode with and without the field | none |
| Engine test (real `torlnk serve`, temp dirs, no network) | Start with `--to A`, stop, pre-write a `queue.json` item with `dir` under a nonexistent path and status `downloading`, run launch repair, start with `--to B` | The repaired item comes back `paused` from `/downloads`; restart with a new `--to` is healthy; stop-to-healthy time is logged | Transfer behaviour |

**`AppModel` glue (not a seam).**
- `add(_:to:)` is the serial funnel of D2.
- `ensureEngineDir(_:)`.
- `startEngine` runs sweep, repair and resolve before spawn (make `EngineProcess.sweepOrphan` callable from the Kit).
- `volumesChanged(_ event:)` runs the planner's output, including the stop, edit, start cycle.
- A relocation driver runs on each refresh.
- The post-metadata check runs once per item.
- The background existence cache.
- `pauseDownloads(onVolume:)`.
- `EngineCall.add` and Retry carry a destination (the ledger's `requestedDir`).

**`Settings`.** Add `recentDestinations` and `lastEngineDir`.

**`AppEnvironment`.** Add `stagingDir` and `ledgerFile`.

**App target.**
- `AppDelegate` observes `NSWorkspace.shared.notificationCenter` (`didMount`, `willUnmount`, `didUnmount`) and re-scans on `didBecomeActive`, forwarding to the model.
- New `DestinationPicker.swift`.
- Changes to `SettingsView`, `SearchView`, `AddMagnetSheet`, the Open panel code, row view, inspector, banners, and the commands and context menus.

## Vertical slices

Each slice ends with `swift build` and `swift test` green, and `pgrep -fl "torlnk.*serve|cli.cjs serve"` printing nothing.

1. **Classify and locate (Kit).**
   - Red tests: `DestinationClassifier`, the `VolumeFacts` adapter smoke test, the `FinishedItemLocator` sanitised fallback, `DestinationLedger`.
2. **Funnel and per-add destination.**
   - Red tests: `EngineDirResolver`, `WriteProbe`, `AddResult`, the engine restart test.
   - Build: the `AppModel.add(_:to:)` funnel, sticky engine dir, `setDownloadDir` without restart, recents, `DestinationPicker` in all three places, the Settings row.
   - Owner check: download to an external drive and a NAS folder; note any macOS prompt and what it names.
3. **Checks.**
   - Red tests: `TorrentMetaReader`, `DestinationChecks`, `EngineErrorText`.
   - Build: alerts, the post-metadata hold, the resume re-check, "Download Somewhere Else…".
   - Owner check: a FAT32 stick with a file over 4 GB, if one is to hand.
4. **Online drives.**
   - Red tests: `StagingPlanner`, `Relocator`, `PlacementDecorator` relocation cases.
   - Build: the staging folder, the relocation driver, moved-item locate, Open, Quick Look and Trash, Share suppression, row and inspector text.
   - Owner check: one small item into iCloud Drive and one into a CloudStorage drive; relaunch mid-list and confirm "In Google Drive" persists.
5. **Disconnects.**
   - Red tests: `VolumePlanner`, `StateFileEditor`, the launch-repair engine test, the remaining `PlacementDecorator` cases.
   - Build: the workspace observers, launch repair, banner, eject pause, remount resume and rebase, the background existence cache.
   - Owner check: eject mid-download, replug, and unplug without ejecting.
6. **Polish.**
   - "Checking downloaded data…" after restarts; performance hints; accessibility labels on picker and icons.
   - An `impeccable` pass on picker, alerts and row states.
   - README section: where things go, staging, permissions.
   - A "see drives-plan.md" line in `plan.md` D3.
   - `code-review`, then the release bundle build only if the `pgrep` guard is empty.

## Risks

- **Restart re-hash.** Adding to a different drive while a large download is active stalls that download for the length of a full re-check. D2 reduces how often this happens; it cannot remove it without a torlink change. A per-add `dir` on `/add` upstream would.
- **TCC attribution to the child** is expected but unverified. The probe is the mitigation; the owner check in slice 2 confirms it.
- **`willUnmount` timing.** The pause may land after Finder's unmount attempt, so the first eject can still say "in use". The explicit "Pause Downloads on" item is the reliable path.
- **Unclean disconnect** can crash or hang the engine on I/O. The existing auto-restart, followed by launch repair, covers a crash. A hung SMB write is not detectable.
- **Network shares often lack a UUID.** Identity falls back to the remount URL, then the name. Two shares with the same name on different servers and no URL would be confused.
- **State-file edits** depend on torlink's unversioned format. They are done only with the engine stopped, preserve unknown keys, and do nothing on parse failure.
- **Cross-volume move into an online folder** exposes a partial copy to the provider while copying. This is rare, because CloudStorage normally lives on the home volume.
- **A provider may evict moved files** ("Optimise Mac Storage"). Open and Quick Look go through Finder and re-download. The app never reads their contents itself.
- **History is capped at 500.** A moved item pushed out of history disappears from the list; its files stay.
- **Staging uses the boot disk.** A download bigger than the internal free space cannot go to an online drive. The space check says so.
- **Legacy cloud folders** (a plain `~/Dropbox` not backed by File Provider) classify as internal and are written directly.
- **Reserved-character behaviour on FAT and exFAT** is unverified, hence only a warning.

## Out of scope

- Any change to torlink (`src/`).
- Moving an existing item's data between drives (Transmission's "Move Data").
- Copy progress for the move to an online drive.
- Sharing items that live in an online drive.
- Mounting or reconnecting network shares on the user's behalf.
- Per-file selection.
- Download and incomplete-folder split for non-online drives.
- Watching free space continuously (only at add, at metadata, and through engine errors).
- Ejecting drives from the app.
- Security-scoped bookmarks (the app is not sandboxed).
- UI tests, network tests, disk-image tests.
- Localisation.
