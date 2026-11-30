# Per-file selection plan

**Status (2026-11-30): built** as planned, slices 0 to 11. Differences from the reading below, found by the vitest and loopback checks:
- webtorrent's `file.downloaded` miscounts a file that ends exactly on a piece boundary (it subtracts a whole piece), so the engine counts a done file as its full length and clamps the rest; `verify-file-selection.ts` ends its torrent on a boundary to cover it.
- The loopback check confirmed `deselect`, `idle`, `file.done` and `Selections.remove` behave as read; `lo0` binding works, so no `DOWNLINK_LOOPBACK_TESTS` gate was needed.
- The installer's self-test now returns the engine's features (`SelfTestResult`) instead of an optional reason.
- `upstream-watch.sh` checks the patches with `git apply --check` (git am has no check mode).

## Goal

For a multi-file torrent, show its files and let the user pick which ones to download. Everything is selected by default. The bundled torlink carries a small patch that adds the selection API to `serve`, and the same change is offered upstream so the patch can go away later.

## Findings from torlink/webtorrent source

Read-only mode stopped me cloning, so I read torlink at tag v1.11.1 through the GitHub API and webtorrent 3.0.21 from the staged payload in `~/Library/Caches/Downlink/build/engine/current`. Nothing was run; the webtorrent behaviours below come from reading and need the loopback check in slice 1.

### Upstream state
- **Pin is current.** Tag v1.11.1 is commit `5e89f6fd067c28f2c091c4beb9a82838e1b34cc5`. npm latest is 1.11.1, and `main` is one commit ahead (only `nix/package.nix`).
- **Upstream has declined this feature five times.** PRs #42, #67, #87, #124 and #159 were closed unmerged, and issue #83 was closed "not planned" on 2026-11-04. The maintainer's reasons: enter means download with zero decisions, everything is seeded whole so packs don't rot, and it is a new TUI panel and subsystem.
- **All five were TUI features.** None proposed a headless-API-only change, which is our only opening. Plan for the patch being permanent.

### torlink
- **Build shape.** `dist/index.js` is a single minified ESM bundle (132 KB) with every dependency external (`webtorrent`, `parse-torrent` and the rest are imported from `node_modules`). `dist/cli.cjs` and `dist/webrtc-stub.mjs` are copied by `scripts/postbuild.cjs`. A rebuilt `dist/` can replace the npm one without touching dependencies.
- **`/downloads` has no file data.** `statusPayload` returns id, name, status, progress, peers and speed. `QueueItem.files` is only a count.
- **`/add` with a `.torrent` does not store it.** It converts the bytes to a magnet, so metadata still comes from the swarm. The `.torrent` is saved to `data/torrents/<id>.torrent` only when metadata arrives.
- **State files pass unknown fields through.** `loadQueue`, `reconcileQueue` and `loadHistory` keep objects whole, so a new `selectedFiles` field survives an unpatched engine. It is ignored there, not dropped.
- **One torrent lives through download and seeding.** `complete()` records history and `beginSeed()` adopts the live torrent. After a restart, `startSeeding(h)` re-adds it from history with everything selected.
- **Stray detection.** A seed with `progress < 1` and `speed > 0` after a 10 s grace is flagged missing and removed.
- **Magnets pass through verbatim.** `parseMagnet` keeps the string, so `x.pe=127.0.0.1:<port>` reaches webtorrent (`peerAddresses`). `torlnk seed <path>` creates a torrent and seeds it, and takes `--peer-port` and `--interface`.
- **Playlists.** `writePlaylists` uses `engine.filePaths(id)`, which lists every file. Downlink does not turn playlists off.
- **Delete.** `deleteSeedData` removes `dir/<name>` whole.

### webtorrent 3.0.21
- **Default selection.** On metadata it selects pieces `0…n-1`, unless `opts.deselect` is set. With `deselect` unset, the startup verify pass calls `select(index, index)` for every missing piece (`_markUnverified`), which would undo a selection made in the `metadata` handler. A partial selection therefore needs `deselect: true` at add, then `file.select()` per wanted file.
- **`done` means all files.** `_checkDone` sets `done` only when every file is done, so a partial selection never emits `done`. It emits `idle` when the selection list empties, and `file.done` is set per file.
- **Progress counts the whole torrent.** `torrent.progress`, `downloaded` and `length` ignore selection. `file.downloaded` counts only the file's own bytes, boundary pieces included.
- **Boundary pieces touch neighbours.** `fs-chunk-store` writes a shared piece into both files. A skipped file before a wanted one gets a write near its end (a sparse file of full apparent size on APFS). A skipped file after a wanted one gets a short head.
- **`so=` magnets.** webtorrent honours BEP 53 `so=` only when `deselect` is unset.

### Downlink
- **File lists are already readable.** `TorrentMetaReader` parses `data/torrents/<id>.torrent` in the same file order webtorrent uses, so indices match.
- **Staging covers exFAT, FAT and online drives.** `DestinationInfo.isStaged`; `Relocator.move` moves `Staging/<name>` whole.
- **Updates must be newer than the bundled version.** `EngineResolver` then prefers them, so any npm release above 1.11.1 would replace the patched engine.
- **`FinishedItemLocator.largestMedia`** picks the biggest media file by logical size, which could be a sparse stub of a skipped file.

## Decisions

- **F1. Patch the source, not the dist.** Build torlink at the pinned commit with `engine/patches/*.patch` applied and overlay the resulting `dist/`. The minified dist cannot be reviewed or rebased.
- **F2. Selection is a list of file indices; absent means all.** `selectedFiles?: number[]` in `queue.json` and `history.json`. An empty list means "download nothing yet", and such an item never completes.
- **F3. The default path stays byte-identical.** `deselect: true` is passed only when a selection exists, so `so=` magnets and every unselected torrent behave as today.
- **F4. Progress and size follow the selection.** The engine reports selected bytes as the total, so `queue.json` `totalBytes`, the history size, ETA and the app's space reservation all become selected bytes with no app change.
- **F5. Skipped files are left alone on direct destinations.** This is non-destructive and matches Transmission. The Files tab marks them "Skipped". Staged items move only the chosen files.
- **F6. Selection is editable only while the item is in the queue.** Finished items show the list read-only.
- **F7. Version stays 1.11.1; capability is advertised.** `/health` gains `features: ["file-selection"]`, and `engine.json` gains `features`.
- **F8. An update must have every feature the bundled engine has.** Until upstream merges, npm releases fail the self-test with a plain reason and are not offered again. Owner call: the alternative is letting users trade file picking for newer search sources, which needs a guard that pauses partial items first.
- **F9. Default add is unchanged.** Search's Download, a pasted magnet and a dropped file start everything. Files are picked in the Inspector, in a sheet for an opened `.torrent`, or with an opt-in "Choose Files…" for magnets.
- **Rejected: a Node preload that monkeypatches webtorrent.** It would survive npm updates but depends on webtorrent internals and cannot go upstream.

## Engine patch spec

One commit, `feat: choose which files a torrent downloads over the serve API`. No TUI change, no new dependency.

### API
- `GET /health` returns `{ ok, version, features: ["file-selection"] }`.
- `POST /add` accepts `files?: number[]` with a magnet or a `.torrent`. A value that is not an array of non-negative integers gets 400 `invalid files`.
- `GET /files/<infohash>` returns `{ id, files: [{ index, path, length, downloaded, selected }] }` for an attached torrent with metadata. It returns `{ id, files: null }` for a known torrent that is paused or still waiting for metadata, and 404 `no such torrent` otherwise.
- `POST /control { id, action: "select-files", files: number[] | null }`. `null` selects everything. An out-of-range index, when the count is known, gets 400 `invalid files`. A finished torrent gets 400 `torrent is not downloading`.

### Engine (`src/download/engine.ts`, `src/webtorrent.d.ts`)
- **`add()` takes an optional `selected`.** It is kept in the `Registration`, so a network rebuild re-applies it.
- **Attach.** With a selection, pass `deselect: true`. On `metadata`, drop out-of-range indices and call `file.select()` for each wanted file. If none are left from a non-empty list, select everything and clear the selection (fail soft).
- **`select(id, indices | undefined)`.**
  - Not attached: update the registration only.
  - Attached without `deselect` and not yet `ready`: re-attach, because the verify pass would re-select pieces.
  - Otherwise in place: deselect unwanted files first, then select wanted ones. This order restores shared boundary pieces and keeps peer interest.
- **Done.** `done` behaves as today. On `idle`, fire `onDone` once if the selection is non-empty, the torrent is ready and every selected file is `done`.
- **`stats()`.** With a selection, total is the sum of selected lengths, downloaded is the sum of `file.downloaded`, progress is clamped to 1, and time remaining is derived from those.
- **`files(id)`** feeds `GET /files`. **`filePaths(id)`** returns only selected paths, so playlists skip stubs.

### Queue and persistence (`queue.ts`, `types.ts`, `history.ts`, `runtime.ts`)
- `AddInput.selectedFiles`, `QueueItem.selectedFiles` and `HistoryItem.selectedFiles`. `startEngine` and `startSeeding` pass them to the engine.
- `selectFiles(id, indices)` updates the item, persists, and calls the engine when the item is downloading. A paused or queued item just persists.
- `onMetadata` receives the selected total. `recordHistory` carries the selection, so a restored partial seed verifies as complete and never trips stray detection.
- Remove, delete, the seed reaper and seed-time need no change.

### Tests in torlink's suite
- `engine.selection.test.ts`: a fake torrent with `files`, `select` and `deselect` spies. Covers the `deselect` option, select order, the re-attach rule, `idle` to `onDone`, an empty selection never finishing, and selection-relative stats.
- `queue.selection.test.ts`: persistence, restore, history carry-over, `startSeeding` passing the selection, and the rejection of finished items.
- `serve.test.ts` additions: `features`, `/add` with `files`, `/files/<id>`, `select-files` outcomes.
- `scripts/verify-file-selection.ts`, modelled on `verify-seeding.ts`: two real webtorrent clients on loopback and a three-file torrent with unaligned boundaries. Proves a partial selection reaches done, the skipped middle file is incomplete, and a restart keeps it.

## Shipping the patch

- **Pins in `engine/versions.env`.** `TORLINK_REPO`, `TORLINK_COMMIT=5e89f6fd067c28f2c091c4beb9a82838e1b34cc5` and `ENGINE_FEATURES=file-selection`.
- **`engine/patches/0001-….patch`** in `git format-patch` form, so it applies with `git am` and doubles as the upstream commit.
- **New `scripts/torlink-src.sh`.**
  - `checkout`: `git fetch --depth 1` the pinned commit into `<cache>/torlink-src/<sha>`, confirm `git rev-parse HEAD`, confirm its `package.json` version equals the pin in `engine/package.json`, then `git am` the patches.
  - `test`: `npm ci --ignore-scripts`, typecheck and vitest.
  - `refresh`: regenerate the patch files with `--zero-commit --no-signature`.
- **`make-engine.sh` gains a step after `npm ci`.**
  1. Check out and patch the source.
  2. `npm ci --ignore-scripts` with torlink's own lockfile, using the isolated npm.
  3. `tsc --noEmit`.
  4. Run tsup and `postbuild.cjs` through node directly.
  5. Copy `dist/index.js`, `cli.cjs` and `webrtc-stub.mjs` over `node_modules/torlnk/dist/`.
- **Cache key.** Add `engine/patches/*` and the new script to the key.
- **Manifest.** `bundletool manifest` takes the features and writes them to `engine.json`.
- **Reproducibility.** The source is pinned by commit, the dev dependencies by torlink's lockfile, and the runtime dependencies by ours. As a one-time check, build the unpatched tag and compare `dist/index.js` with npm's sha256. Log the result; it is not a gate.
- **Notices.** Add `Resources/licenses/TORLINK-PATCHES.txt` (commit, patch names, "modified by Downlink"), and copy the patch files beside it. README "What's inside" says the same.
- **`bump-engine.sh`** resolves `v<version>` to a commit, updates the pin, and stops if the patch no longer applies.
- **`upstream-watch.sh`** also runs `git am --check` against the newest tag and notifies when a rebase is needed.

## Updater interplay

- **Runtime truth.** After each engine start, the app reads `/health` once and stores the features. File picking is offered only when `file-selection` is present.
- **Manifest.** `EngineManifest.features` is optional. The updater writes what the self-test's `/health` reported.
- **Resolver.** An update is usable only if its features include all of the bundled engine's. Updates installed before this release have none, so they are dropped and deleted like stale ones.
- **Installer.** The self-test returns the features. A release missing any is rejected with: "torlink 1.12.0 doesn't include file picking yet, so Downlink kept 1.11.1. A Downlink update will bring it."
- **When upstream merges,** npm releases pass with no app change. The patch is then removed at the next pin bump.
- **Without the capability** (developer override, `DOWNLINK_TEST_TORLNK`): the Files tab lists files read-only and the add sheet is skipped.
- **README** "Updating torlink" documents this until upstream merges.

## UI spec

- **Inspector, new Files tab.**
  - Header: "8 of 12 files · 4.20 GB of 31.5 GB", with Select All and Select None.
  - A lazy list: checkbox, name with middle truncation, folder path beneath, size, and percent while downloading.
  - A toggle applies at once (coalesced over about 400 ms). The last checked box cannot be cleared.
  - Widening the selection runs the space check first and refuses with the existing alert.
  - Finished items are read-only: "Finished. To get other files, remove it from the list and add it again."
- **Row.**
  - A partial item's progress line uses the selected size and ends "· 8 of 12 files".
  - Inspector General's Size reads "4.20 GB chosen of 31.5 GB".
  - The context menu and Transfers menu gain "Choose Files…", which opens the Inspector on Files.
- **Opening one `.torrent` with more than one file.** A sheet lists the files, all checked, with the destination picker and Add as the default button. Several files opened at once add everything with no sheet.
- **Magnets and search results.** A click downloads everything as today. The Download menu and the Add Magnet sheet offer "Choose Files…". That adds with `files: []`, the row reads "Choose files to start", and the sheet opens when the file list arrives. Cancel removes the item.
- **Checks.** Pre-add and resume checks use the selected bytes and the largest selected file.
- **Staged items.** Move only the chosen files, keeping subfolders and fs-chunk-store's file-name sanitising, then delete the staging folder. Move progress uses the selected total.
- **Opening a finished partial item** considers only chosen files.
- **The `.torrent` copy** is unchanged and still describes the whole torrent.

## Seams

| Seam | Catches | Misses |
|---|---|---|
| torlink vitest: engine, queue, serve | Option passing, select order, the re-attach rule, done on idle, persistence, API outcomes | Real webtorrent behaviour |
| `verify-file-selection.ts` on loopback | Partial reaches done, boundary pieces, restart keeps the selection | Real swarms, large torrents |
| `FileSelection` (pure) | Default all, toggles, the payload (`nil` when all), byte sums, out-of-range indices | UI behaviour |
| Decoders: `Health.features`, the files payload, `selectedFiles` in state files | Missing and odd fields | Future shapes |
| `DownlinkAPI` against a stub | Request bodies for add, files and select-files; error mapping | The real engine |
| `EngineResolver` and `UpdateInstaller` | The superset rule, deletion of stale updates, rejection wording | Real npm |
| `Relocator` on temp dirs | Only chosen files move, sanitised names, leftovers removed | Real drives |
| Real-engine test on the staged payload | Only chosen files complete, end to end | Internet peers |
| `BundledEngineSmokeTests` | `/health` features match `engine.json` | Transfers |

**Real-engine test.** A second engine runs `torlnk seed` on a temp three-file folder with a fixed `--peer-port`. The test adds `magnet:?xt=urn:btih:<hash>&x.pe=127.0.0.1:<port>` with `files: [0, 2]`, waits for history, and compares bytes on disk. Both engines set `TORLINK_INTERFACE=lo0` so nothing leaves the machine. That binding is unverified; if `lo0` is refused, gate the test behind `DOWNLINK_LOOPBACK_TESTS=1`. It returns early when the capability is absent.

## Vertical slices with verify steps

Slice 9 is optional for the first release (owner call).

0. **Preflight.** Confirm npm latest is still the pin; if not, bump first. Run upstream's suite unpatched. Verify: vitest green.
1. **Patch: engine.** Red: `engine.selection.test.ts`. Verify: typecheck, vitest, and the loopback script.
2. **Patch: queue and persistence.** Red: `queue.selection.test.ts`. Verify: vitest.
3. **Patch: serve API, help text, README lines.** Red: `serve.test.ts`. Verify: vitest, `npm run build`, then `torlink-src.sh refresh`.
4. **Shipping.** Build: pins, `torlink-src.sh`, `make-engine.sh`, manifest features, notices, bump and watch scripts. Red: the smoke test for features. Verify: `make-engine.sh`, `swift test`, the dist sha comparison.
5. **Kit.** Build: decoders, `FileSelection`, API client, capability, resolver and installer rules. Verify: `swift test`.
6. **Real-engine test.** Verify: `swift test`; `pgrep -fl "cli.cjs serve"` prints nothing.
7. **Inspector Files tab, row text, menus (impeccable).** Verify: `swift build`.
8. **Add sheet for `.torrent`, checks with a selection, staged move, locator.** Red: `Relocator` and checks tests. Verify: `swift test`.
9. **"Choose Files…" for magnets.** Verify: `swift test`, `swift build`.
10. **README and docs, then code-review and fixes.**
11. **Upstream draft.** Write `docs/upstream-pr.md`. Push nothing.

## Upstream PR plan

- **Issue first.** Reference #83 and the maintainer's reasons. Frame it as a `serve` API for front ends: no TUI change, no new key, default behaviour identical, partial items still seed what they have.
- **Scope.** The one commit above, the vitest files, the verify script, two help lines and two README lines. Nothing OS-specific.
- **PR body.** Follows the template: what and why, typecheck clean, tests pass, new logic tested.
- **Mechanics.** The branch goes to the owner's fork. The coordinator opens the issue and PR only with the owner's go.
- **If declined.** Keep the patch and rebase at each pin bump. Publishing a fork to npm would bring in-app updates back, at the cost of the owner publishing each release.

## Risks

- **Upstream is likely to say no.** The patch then needs a rebase for every torlink release, and in-app engine updates stay held back.
- **Held-back updates delay search-source fixes** until a Downlink release.
- **Stubs of skipped files on direct destinations.** They are harmless on APFS. HFS+ has no sparse files, so a stub may take the skipped file's full size and the write can fail with "The drive is full". Network shares are unverified. Adding `hfs` to `cannotHoldHoles` would stage those drives; this is an owner call.
- **webtorrent semantics are from reading.** The loopback script is the check, especially `idle`, `file.done` and `Selections.remove` on adjacent ranges.
- **An older app, or an unpatched engine, ignores `selectedFiles`** and downloads everything.
- **A user with an npm update above the pin** is moved back to the patched bundled version. Slice 0 avoids this by pinning the newest tag.
- **Build unknowns.** esbuild under `--ignore-scripts`, and whether tsup reproduces npm's dist, are both unverified.
- **Very large file lists** in a 300-point inspector.

## Out of scope

- Per-file priorities, and a folder tree with tri-state checkboxes.
- Getting more files from a finished item.
- Part files for boundary pieces, and deleting stubs on direct destinations.
- Storing an uploaded `.torrent` at `/add` (a separate upstream fix).
- A footprint-aware space check for drives without sparse files.
- Any TUI change in torlink.

## Builder constraints

- **Skills.** karpathy-guidelines; tdd; impeccable for UI; code-review at the end.
- **Never launch the app.** Use `swift build` and `swift test`.
- **Bundle and DMG builds** only if no Downlink is running.
- **Network.** Build scripts may download from npm and GitHub, pinned and verified. Tests must not.
- **Off limits.** No sudo, no lldb, no global installs.
- **Upstream.** Nothing is pushed to baairon/torlink, or to a fork, without the owner's go.

## Owner decisions (2026-11-30)

- F8 confirmed: hold back npm torlink releases that lack `file-selection`; new torlink versions arrive with Downlink releases (which now update in-app).
- Pick files everywhere: Inspector Files tab, the sheet for an opened `.torrent`, AND slice 9 "Choose Files…" for search results and magnet links in the first release.
- Stage HFS+ drives too: add `hfs` to `VolumeFacts.cannotHoldHoles` (and rename it if the name no longer fits), so skipped-file stubs never land on HFS+ drives.
- Upstream: write `docs/upstream-pr.md` only; nothing is opened or pushed to baairon/torlink or a fork without the owner's go.
