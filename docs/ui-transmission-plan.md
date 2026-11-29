# Downlink for Mac: Transmission-style interface plan

## Goal

Replace the sidebar window (Search / Downloads / Finished) with one Transmission-style main window: unified toolbar, filter bar, a single transfer list holding active and finished items, and a bottom status bar. Search moves to its own window, and an inspector panel is added. Engine, polling, search runner and every existing DownlinkKit seam stay as they are. New logic lands in DownlinkKit as pure functions; everything else is view-layer.

**Licence rule.** Transmission is GPL; this fork is MIT. Reproduce layout, behaviour and visual language natively in SwiftUI/AppKit. Do not copy Transmission code, `.strings` or xib text verbatim, icons, or image assets. Use SF Symbols and system colours, and write every label and status string fresh from this document. (Several `macosx/` files carry an MIT header; the rule holds regardless.)

## Constraints for the builder

- Skills: `karpathy-guidelines`; `tdd` (red first, only at the seams named below); `impeccable` for the views; `code-review` at the end.
- Never launch the app; the owner has the Debug build open. Use `swift build` and `swift test` while working. Run `scripts/build-app.sh` only at the end, and only if `pgrep -f "Downlink (Debug).app"` prints nothing.
- No UI tests, no network tests, no lldb.
- Modify nothing outside `mac/`.

## Reference findings

Read from `transmission/transmission`, folder `macosx/`. I did not view screenshots (the README links none); geometry comes from the xibs.

| File | What it shows |
|---|---|
| `Controller.mm` | Unified toolbar style, hidden window title. Default toolbar: Create, Open, Remove, space, Pause/Resume All (segmented), flexible space, Share, Quick Look, Filter toggle, Inspector. Open Address and Pause/Resume Selected exist only via customisation. Row heights are 62 (regular) and 22 (compact); status and filter bars are 24. Window accepts file and URL drops. |
| `Base.lproj/MainMenu.xib` | Shortcuts: ⌘O open, ⌘U open address, ⌘Y Quick Look, ⌘T compact view, ⌘I inspector, ⌘B status bar, ⌘F filter bar, ⌘. and ⌘/ pause and resume selected, ⌥⌘. and ⌥⌘/ pause and resume all, ⌘R show in Finder, ⌘C copies magnet links, ⌘V adds from the pasteboard. Sort by: queue order, activity, date added, name, progress, ETA, size, state, tracker, plus reverse. Window bottom holds an action (ellipsis) button, a tortoise speed-limit button, a clean-up button and an "N transfers" count. |
| `FilterBarController.mm`, `FilterBar.xib` | Group popup, recessed scope buttons (All, Active, Downloading, Seeding, Paused, Error), mini search field at the right searching by name or tracker. ⌥⌘F focuses the field. |
| `StatusBarController.mm`, `StatusBar.xib` | Ratio/transfer popup at the left; global ↓ and ↑ rates at the right. In current Transmission this strip is a titlebar accessory under the toolbar, not at the window bottom. |
| `TorrentTableView.mm`, `TorrentCell.mm`, `SmallTorrentCell.mm` | Regular row: 36 pt icon (caution badge on error), title, 10 pt progress line, 14 pt bar with pause/resume and reveal buttons to its right, 10 pt status line. Hovering a button swaps the status line for a hint. Compact row: 16 pt icon, title, right-aligned short status; the bar sits behind the row; hover swaps the status for the two buttons. Alternating rows only in regular mode. Space is Quick Look; Esc deselects. |
| `ProgressBarView.mm`, `ProgressGradients.mm` | Blue downloading, green seeding, yellow checking, muted blue/green waiting, grey stopped, red unavailable. |
| `Torrent.mm` | Progress line is "have of total (percent)" plus remaining time; status line is state and peer counts plus rates; a short status drives compact mode. |
| `InfoWindowController.mm`, `InfoGeneralView.xib`, `InfoActivityView.xib` | Floating panel that follows the selection. Tabs: General, Activity, Trackers, Peers, Files, Options. General has pieces, hash, privacy, creator, date, comment, data location with reveal. Activity has state, progress, have, downloaded, uploaded, ratio, dates, elapsed time, error. |
| `Badger.mm`, `BadgeView.mm` | Dock tile content view draws the app icon plus down and up rate pills; redraws only when the displayed values change. |

## Decisions

**D1. Search is its own window, "Find Torrents" (⌘F).**
- Transmission keeps auxiliary tools in separate windows, so this is the idiom its users expect.
- A sheet would block the list, and the results table needs about 760 pt while the main window should shrink to Transmission's narrow shape.
- The existing `SearchView` moves in unchanged. Download adds to the main list and the window stays open.
- ⌘F goes to Find Torrents (Downlink's primary action) instead of Transmission's filter-bar toggle. ⌥⌘F still focuses the filter field, which filters the transfer list by name only.

**D2. Closing the main window still quits.** With extra windows, `applicationShouldTerminateAfterLastWindowClosed` no longer suffices. A `WindowAccessor` (`NSViewRepresentable`) hands the main `NSWindow` to `AppDelegate`, which calls `NSApp.terminate(nil)` on its `willCloseNotification`. The existing quit confirmation and `reopenWindow` path are kept.

**D3. One unified list.** A `TransferRow` per item, in "queue order": downloads in engine order, then finished items in `history.json` order. A finishing download keeps its id and position data and simply changes state, so the 1.4 s `completing` linger in `AppModel.refresh` and the checkmark crossfade are deleted.

**D4. One bottom bar.** Transmission's rates strip and bottom button row are merged into a single bottom status bar, as the brief asks. Downlink has no ratio statistics to fill a second strip.

**D5. Vocabulary stays "Sharing".** Menus, status lines and Settings already use it, so the filter button reads "Sharing" too. If the owner prefers "Seeding", it is a one-constant change in `TransferFilter.title`.

**D6. Resume never starts sharing.** Owner decision: sharing is off by default. Resume and Resume All act on paused and failed downloads only. Sharing a finished item is a separate, explicit "Share" action. Pause and Pause All also stop sharing.

**D7. Filters.** All, Active, Downloading, Sharing, Paused, Finished, Error. "Finished" is added because finished-not-sharing is the normal end state here; Transmission would file it under Paused, which misleads. The group popup is omitted (no groups).

**D8. Inspector is a floating panel** (`UtilityWindow`, macOS 15), toggled by ⌥⌘I and a toolbar button, with General and Activity only. Trackers, Peers, Files and Options are not shown at all: the serve API has no data for them, and disabled tabs would promise features.

**D9. Row modes.** Normal (62 pt, two text lines) and compact (22 pt), toggled by View > Compact View (⌘T), stored in `@AppStorage("compactRows")`.

**D10. Dock badge is in scope.** It redraws from the existing poll tick only when the displayed text changes, so it adds no timer.

**Omitted because the engine cannot back them:**
- Speed limits and the tortoise button.
- Ratio, total-transfer statistics, and upload rate while downloading.
- "N of M peers" (only a connected count exists).
- Pieces bar and availability.
- Groups, tracker search and tracker sort.
- Create Torrent, Save/Share Torrent File, Move Data, Rename.
- Verify Local Data and Update Tracker.
- Per-file lists and priority.
- Statistics and Message Log windows.
- "Resume right away" (no queue bypass).
- Toolbar customisation.
- Added date on finished items (`history.json` has only `completedAt`).

## Window spec

**Main window.** `Window(AppInfo.name, id: "main")`, `.windowToolbarStyle(.unified)`, `.toolbar(removing: .title)`, minimum 520×320, default 640×480. Top to bottom: toolbar, filter bar, banners, list, notice bar, status bar.

### Toolbar (in order)

| # | Item | SF Symbol | Shortcut | Action |
|---|---|---|---|---|
| 1 | Open | `folder` | ⌘O | `NSOpenPanel` for `.torrent` (multiple) → `addTorrentFile` |
| 2 | Open Address | `link` | ⌘U | Existing `AddMagnetSheet`, prefilled from the clipboard |
| 3 | Remove | `nosign` | ⌫ | Remove selection from the list (confirmation rules below) |
| – | space | | | |
| 4 | Pause / Resume selected (`ControlGroup`) | `pause.fill`, `play.fill` | ⌘. / ⌘/ | |
| 5 | Pause All / Resume All (`ControlGroup`) | `pause.circle`, `play.circle` | ⌥⌘. / ⌥⌘/ | |
| – | flexible space | | | |
| 6 | Update (only when `availableUpdate` is set) | existing `UpdateButton` | | |
| 7 | Find Torrents (title and icon) | `magnifyingglass` | ⌘F | `openWindow(id: "search")` |
| 8 | Quick Look | `eye` | ⌘Y, Space | |
| 9 | Inspector | `info.circle` | ⌥⌘I | |

Items 1, 2 and 7 are disabled unless `enginePhase == .running`. Items 3, 4 and 8 are disabled with an empty selection. Every icon-only item gets `.help` and an accessibility label.

### Filter bar

- 28 pt, `.bar` background, hairline below; shown by default (`@AppStorage("showFilterBar")`).
- Left: seven `Toggle`s with `.toggleStyle(.button)` and `.buttonStyle(.accessoryBar)`. Each button's count goes in its tooltip and accessibility value ("Downloading, 2 transfers").
- Right: a small rounded text field, 150 pt wide, prompt "Filter", leading `magnifyingglass`, clear button labelled "Clear filter". It matches the name case-insensitively, with every whitespace-separated word required.
- Window > Next / Previous Filter (⌥⌘→ / ⌥⌘←).

### Row anatomy

All numerals use `.monospacedDigit()`. Sizes use the existing `Format.bytes`. Rates use a new `Format.rate`, identical to `Format.speed` except that zero prints "0 KB/s".

**Normal row (62 pt, alternating backgrounds):**

- 36 pt system file icon from `NSWorkspace.shared.icon(for: UTType)` using the name's extension, or the generic folder icon when the extension is not a known type. Cache by extension. For `failed` and `missing`, overlay a 16 pt yellow `exclamationmark.triangle.fill` at bottom-left.
- Line 1: name, 13 pt medium, middle truncation.
- Line 2: progress line, 11 pt secondary.
- Line 3: bar, 12 pt high, 3 pt corner radius, flat fill, 0.5 pt border at `primary.opacity(0.15)`, track `.quaternary`. Two 16 pt borderless buttons sit to its right:
  - Control button (always visible, as in Transmission):
    - `pause.circle.fill` "Pause" for downloading and queued.
    - `play.circle.fill` "Resume" for paused.
    - `arrow.clockwise.circle.fill` "Retry" for failed (disabled without a magnet).
    - `pause.circle.fill` "Stop Sharing" for seeding.
    - `arrow.up.circle` "Share" for finished.
    - Hidden for missing and unknown.
  - Reveal button: `magnifyingglass.circle.fill` "Show in Finder".
- Line 4: status line, 11 pt secondary. While the pointer is over a button it shows that button's label instead. Failed text is `.red`, except white when `\.backgroundProminence == .increased` (selected row).

**Text formats:**

| State | Progress line | Status line | Compact status |
|---|---|---|---|
| downloading | `503.90 MB of 1.20 GB (42%) – 4m 12s remaining` (have = total × percent; ETA part only when known; `42%` alone when size unknown) | `Downloading from 11 peers – ↓ 3.1 MB/s`. With 0 peers and 0%: `Finding peers…`. With 0 peers and more than 0%: `Stalled – no peers connected` | ETA + " remaining", else `↓ 3.1 MB/s`, else `Finding peers…` |
| queued | as downloading, no ETA | `Waiting to download…` | `Waiting…` |
| paused | as downloading, no ETA | `Paused` | `Paused` |
| failed | as downloading, no ETA | `Error: <text>`, or `Error: download failed` | `Error` |
| seeding | `1.20 GB, uploaded 12.00 MB this session` | `Sharing with 3 peers – ↑ 140 KB/s` | `↑ 140 KB/s` |
| finished | `1.20 GB` | `Finished – not sharing` | `Finished` |
| missing | `1.20 GB` | `Files not found` | `Files not found` |
| unknown | percent only | `Working…` | `Working…` |

Singular is "1 peer".

**Bar colours** (system colours, so light and dark are native):

| State | Fill |
|---|---|
| downloading | `systemBlue` |
| queued | `systemBlue` at 45% opacity |
| seeding | `systemGreen`, full width |
| paused, finished, failed, missing | `systemGray` (finished and missing at full width) |
| unknown | `systemYellow` |

**Compact row (22 pt, no alternating backgrounds):**

- 16 pt icon, name at 12 pt, right-aligned compact status at 11 pt secondary.
- The bar is an 18 pt rounded rectangle behind name and status, in the state colour at 30% opacity.
- On row hover (`.onHover`) the status text is replaced by the same two buttons at 14 pt.

**Motion.** The fill width animates with the existing `.easeOut(duration: 0.35)`, and not at all under Reduce Motion (existing `ProgressBar` behaviour). Colour changes, hover and row order changes are instant. No timers or `TimelineView`.

### Status bar

Bottom, 24 pt, `.bar`, shown by default (`@AppStorage("showStatusBar")`).

- Left, action menu (`ellipsis.circle`, "Quick settings"):
  - Checkmark item "Keep Sharing After Downloads Finish" (`setKeepSharing`).
  - "Stop All Sharing".
  - "Show Downloads Folder".
  - "Settings…".
- Sharing indicator, in the place of Transmission's tortoise:
  - While `sharingCount > 0`: green `arrow.up.circle.fill` with "Sharing 2". Click opens a popover with "Sharing 2 items · 140 KB/s" and a "Stop All" button.
  - Otherwise: secondary `arrow.up.circle` with "Not sharing".
- Privacy button (`exclamationmark.shield`, "About your IP address"): a popover with the existing two sentences ("People you download from can see your IP address." plus the VPN note). The first sentence also appears as a caption under the sharing toggle in Settings and in the empty state.
- Centre: `5 transfers`, `1 transfer`, or `2 of 5 transfers` when filtered. While the engine starts: "Starting the download engine…" (static).
- Right: `arrow.down` + rate and `arrow.up` + rate, 64 pt fixed-width fields, each announced as "Download speed" / "Upload speed".

### Selection, mouse and keyboard

- `List(selection: $ui.selection)` with `Set<String>`.
- `.contextMenu(forSelectionType: String.self, menu:primaryAction:)`. Double-click opens a finished or seeding item (file, largest media file, or folder, as today) and shows the inspector for anything else.
- `.onDeleteCommand` removes; ⌥⌘⌫ is Remove and Delete Files.
- `.onKeyPress(.space)` and ⌘Y run Quick Look through `.quickLookPreview`, for finished and seeding items that exist on disk.
- `.onExitCommand` deselects.
- `.onCopyCommand` copies the selection's magnet links, one per line.
- `.onPasteCommand` keeps today's behaviour: a magnet in the clipboard opens the prefilled sheet.
- Dropping `.torrent` files anywhere on the window keeps the existing `dropDestination` and dashed outline.

### Context menu

On a row:
- Pause, Resume, Retry, Share, Stop Sharing (only those that apply to the selection).
- Open, Show in Finder, Quick Look.
- Copy Magnet Link, Copy Info Hash.
- Remove From List, Remove and Delete Files…
- Show Inspector.

On empty space: Open Torrent File…, Open Magnet Link…, Find Torrents…, Show Inspector.

### Remove confirmations

- **Remove From List.** No prompt unless a selected item is downloading, queued or seeding. Then: "Remove “<name>” from the list?" (or "Remove 3 transfers from the list?") with the message "It is still active. Files already downloaded stay on disk."
- **Remove and Delete Files.** Always prompts, destructive: "Delete the files for “<name>”?" with "They are deleted from disk, not moved to the Trash. This can't be undone."

### Menus

- **File:** Open Torrent File… ⌘O, Open Magnet Link… ⌘U, Find Torrents… ⌘F, Quick Look ⌘Y, Copy Magnet Link.
- **View:**
  - Compact View ⌘T.
  - Sort Transfers By ▸ Queue Order, Activity, Date Added, Name, Progress, Time Remaining, Size, State; Reverse Order.
  - Show/Hide Inspector ⌥⌘I, Status Bar ⌘B, Filter Bar (no shortcut).
  - Filter Transfers ⌥⌘F (focuses the field).
- **Transfers:**
  - Pause Selected ⌘., Resume Selected ⌘/.
  - Share, Stop Sharing.
  - Remove From List ⌫, Remove and Delete Files… ⌥⌘⌫, Remove All Finished From List.
  - Show in Finder ⌘R.
  - Pause All ⌥⌘., Resume All ⌥⌘/, Stop All Sharing.
- **Window:** Next / Previous Filter.
- **Downlink:** Settings… ⌘, (existing scene).

### Inspector

300 pt wide. Title "Transfer Inspector".

- **Header:** 32 pt icon, name (two lines), size.
  - Nothing selected: "No transfers selected".
  - Several selected: "3 transfers selected" and total size; the tabs then show only summed size, speeds and uploaded.
- **Tabs:** a segmented picker, General (`info.circle`) and Activity (`waveform.path.ecg`).
- **General:**
  - Name (selectable).
  - Size.
  - Where: path with a reveal button.
  - Info Hash: monospaced, with Copy.
  - Magnet Link: Copy button only.
  - Added: download rows only.
  - Completed.
  - Error: only when present.
- **Activity:**
  - State.
  - Progress: percent and bar.
  - Downloaded: "about 503.90 MB of 1.20 GB".
  - Download Speed.
  - Peers.
  - Time Remaining.
  - Uploaded: "12.00 MB this session".
  - Upload Speed.

### Empty and error states

- **No transfers:** `ContentUnavailableView` "No transfers", description "Find something to download, open a .torrent file, or paste a magnet link. People you download from can see your IP address.", buttons "Find Torrents" and "Open Torrent File…".
- **Filter matches nothing:** "No transfers match" with "Show All".
- **`toolPhase` locating, setup, or engine failed:** unchanged full-window `SetupView` / `EngineFailedView`; the toolbar stays but its engine-dependent items are disabled.
- **Banners** between filter bar and list: the crashed-start banner (existing text and Dismiss) and the untested-version strip (existing text).
- **Notice bar** stays directly above the status bar.

### Settings

- Existing downloads folder and keep-sharing sections; the keep-sharing section gains the IP caption.
- New toggle "Show transfer speeds on the Dock icon" (default on).

### Dock badge

`NSApp.dockTile.contentView` is a small `NSView` drawing the app icon and up to two capsules (down in `systemBlue`, up in `systemGreen`; white text such as "↓ 3.1 M"). It is updated from `AppDelegate` when `model.totals` changes, and calls `dockTile.display()` only when either string changes. It clears when both rates are zero or the engine stops.

## DownlinkKit changes and seams

Existing seams and their tests stay green and untouched, except additive cases. `DownloadRow.detail` becomes unused by views but is left alone in this change (flag it in code review).

| Seam (new or extended) | What | Catches | Misses |
|---|---|---|---|
| `QueueFileItem.addedAt`; `DownloadRow.dir`, `.addedAt` (decoder and merger, additive) | Decode `addedAt` (ms) and carry `dir` so in-progress items can be revealed and dated | Missing or fractional `addedAt`; `dir` passthrough | Whether torlink keeps writing the field |
| `TransferMerger`: a seed with no history entry still yields a `FinishedRow` | Covers the poll where `history.json` has not been rewritten yet | A row vanishing for one poll at completion | Real write timing |
| `TransferList.unify(downloads:finished:missing:) -> [TransferRow]`, `TransferList.totals(_:uploadRate:) -> TransferTotals` | The one row type (`id, name, state, progress, totalBytes, downSpeed, upSpeed, peers, eta, uploaded, error, magnet, dir, addedAt, completedAt`) and `TransferState` (`downloading, queued, paused, failed, seeding, finished, missing, unknown`) | State mapping, queue order, 100% for finished, download total excluding paused items | Whether a state looks right on screen |
| `TransferFilter` (`matches`, `counts`), `TransferSort` (comparator + reverse), `TransferQuery.apply(rows, filter, text, sort, reversed)` | Filter bar, search field and sort menu | Each row in exactly one of the five exclusive buckets; Active = a non-zero rate; multi-word match; stable ties in queue order; nil dates and ETAs sorting last | List rendering and selection |
| `TransferText.progressLine / statusLine / compactStatus`, `Format.rate`, `Format.rateCompact` | Every row and badge string above | Exact formats, singular peer, zero rate, unknown size, stalled vs finding peers | Truncation and layout |
| `TransferActions.plan(_ action, rows:, keepSharing:) -> [EngineCall]`, `TransferActions.removePrompt(rows:, deleteFiles:) -> Prompt?` | Maps Pause, Resume, Share, Stop Sharing, Retry, Remove, Delete and the "All" variants onto `control`, `setSeedTime` and `add` calls | Resume All never starting a seed; Pause stopping seeds; Share sending `seedTime` never before `start-seed`; retry = remove then add; when a prompt is required and its wording | The engine honouring the calls (existing engine tests cover that) |

**`AppModel` changes (thin glue, not a seam):**

- Publish `transfers: [TransferRow]` and `totals`.
- Compute the `missing` id set once per poll with `FinishedItemLocator.path`.
- Add `apply(_ action:, to ids:)`, which runs a plan inside one `perform`.
- Give `locate` and `folder` `TransferRow` overloads.
- Delete `completing`.
- Zero `totals` in `stopEngine`.
- Keep `downloads`, `finished`, `sharingCount`, `uploadRate` and `isKnown`: `NetworkTierTests` and search use them.

**`Settings`:** add `dockBadge`.

**View files (`Sources/DownlinkApp`):**

- New: `MainWindowState.swift` (`@Observable`: selection, filter, filter text, sheets, Quick Look URL, inspector tab), `MainView.swift`, `TransferToolbar.swift`, `FilterBar.swift`, `TransferListView.swift`, `TransferRowView.swift`, `StatusBar.swift`, `TransferCommands.swift`, `InspectorView.swift`, `Banners.swift`, `DockBadgeView.swift`, `WindowAccessor.swift`.
- Changed: `DownlinkApp.swift` (scenes and commands), `AppDelegate.swift`, `RootView.swift` (phase switch only), `SearchView.swift` (drop the navigation title; minimum frame 760×460), `SettingsView.swift`, `ProgressBar.swift` (bar restyle; drop `RowActionsMenu`).
- Deleted: `DownloadsView.swift`, `FinishedView.swift`, `FooterBar.swift`.

## Vertical slices

Every slice ends with `swift build` and `swift test` green, then `pgrep -fl "torlnk.*serve|cli.cjs serve"` printing nothing.

1. **Unified rows (Kit).**
   - Red tests: `addedAt` decode; merger carries `dir` and `addedAt`; seed without history; `TransferList.unify` and `totals`.
   - Then wire `AppModel.transfers` and remove `completing`.
   - Verify: the old views still compile.
2. **Filter, sort, text (Kit).**
   - Red tests for `TransferFilter`, `TransferSort`, `TransferQuery`, `TransferText`, `Format.rate`.
3. **Actions (Kit).**
   - Red tests for `TransferActions.plan` and `removePrompt`; add `AppModel.apply`.
4. **Window shell.**
   - Build: `MainWindowState`; `MainView` with the list (normal rows, selection); status bar; toolbar items 1–5; banners and notice bar; `WindowAccessor` and quit-on-main-close; search window with toolbar item 7; delete the three old views.
   - Owner checks: add by file, by magnet and from search; rows change state in place at completion; closing the main window quits with the search window open; cancelling the quit brings the window back.
5. **Filter bar, sort, compact mode, View menu.**
   - Owner checks: counts in tooltips; ⌘T; ⌥⌘F; the choice survives relaunch.
6. **Row interaction.**
   - Build: row buttons and hover hints; context menus; delete, space and Esc keys; copy; Quick Look; confirmations; Transfers menu; double-click.
   - Owner checks: Resume All leaves finished items unshared; delete always asks.
7. **Inspector.**
   - Build: `UtilityWindow`, toolbar item 9, ⌥⌘I, General and Activity, multi-selection summary.
8. **Dock badge, Settings, polish.**
   - Build: badge view and toggle; IP caption; accessibility labels on every icon-only control.
   - Run an `impeccable` pass over both row modes in light and dark.
   - Update `mac/README.md` and add a "superseded by" line to the UI spec in `mac/docs/plan.md`.
   - Run `code-review`.
   - Run `scripts/build-app.sh release` only if the `pgrep` check is empty.

## Risks

- **Menu enablement.** `Commands` reading an `@Observable` selection may not refresh reliably. Fallback: publish the state with `focusedSceneValue`.
- **`UtilityWindow` is new (macOS 15).** If it misbehaves with quit-on-close or focus, fall back to `.inspector(isPresented:)` as a trailing column.
- **List fidelity.** SwiftUI `List` may fight fixed 22 pt rows or hover tracking. Set `defaultMinListRowHeight` and zero row insets first. An `NSTableView` wrapper is the last resort and needs the owner's agreement.
- **One-poll gap at completion.** If neither the seed nor the history entry is present for one poll, the row disappears briefly and drops out of the selection. The merger change covers the usual case.
- **Derived numbers.** "Have" bytes and ETA come from whole-percent progress, so the text steps coarsely. The inspector says "about".
- **Dock badge when hidden.** Polling slows to 5 s, so the badge lags by that much.
- **Shortcut differences from Transmission** (⌘F, ⌥⌘I) may surprise its users; both are shown in the menus.

## Out of scope

- Everything in the "Omitted" list under Decisions.
- Notifications.
- `magnet:` URL handler and `.torrent` file association.
- Menu-bar or background mode.
- Drag-reordering the queue.
- Toolbar customisation.
- Localisation.
- UI tests.
- Any change to the engine, search runner, updater, or files outside `mac/`.
