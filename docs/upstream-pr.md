# Upstream draft: file selection in `serve`

Nothing here has been opened or pushed. The issue goes first. The PR follows only if the maintainer is open to it, and both wait for the owner's go.

## Mechanics (with the owner's go)

1. Fork baairon/torlink to the owner's account (`ExecuteRelentless/torlink`).
2. Make the branch from the patch, which is already a `git format-patch` commit with the right author:

   ```sh
   scripts/torlink-src.sh checkout          # the pinned v1.11.1 commit with engine/patches applied
   cd ~/Library/Caches/Downlink/build/torlink-src/<commit>
   git switch -c serve-file-selection
   git fetch origin main && git rebase FETCH_HEAD   # main is 1 nix-only commit ahead of v1.11.1
   npm ci && npm run typecheck && npm test
   git push <fork> serve-file-selection
   ```

3. Open the issue below, link it from the PR, and open the PR against `main`.

The commit touches 14 files: engine, queue, history, types, runtime, serve, the webtorrent typings, 2 help lines, 1 README paragraph, 3 test files and the verify script. `npm test` was 514 tests before and 556 after, and `npm run typecheck` is clean.

## Issue

**Title:** serve: let a front end choose which files of a torrent to download

Hi, I know file selection has come up before (#83, and PRs #42, #67, #87, #124 and #159), and I read the reasons it was turned down: enter should mean download with no decisions, packs get seeded whole so they don't rot, and a file picker is a new TUI panel and subsystem to maintain.

This is a narrower ask. I build a macOS front end on `torlnk serve`, and the only change I need is in the HTTP API. Nothing changes in the TUI: no new key, no new panel, and anything added without a file list downloads exactly as it does today, byte for byte (webtorrent's `deselect` option is only passed when a list is given, so `so=` magnets behave as before too).

The API would be:

- `POST /add` takes an optional `files: number[]` (indices in the torrent's order).
- `GET /files/<infohash>` lists `{ index, path, length, downloaded, selected }` once metadata is in.
- `POST /control` gets a `select-files` action with `files: number[] | null`.
- `GET /health` adds `features: ["file-selection"]`, so a client can tell builds apart.

A partial download seeds the files it has, and the choice is saved in `queue.json` and `history.json`, so a restart verifies it as complete instead of flagging it missing.

I have this working with tests and can send a PR if you're open to it. If it's still a no, that's fine, I'll keep it as a patch on my side.

## PR

**Title:** feat: choose which files a torrent downloads over the serve API

### What and why

Closes #<issue>. Front ends built on `serve` can choose which files of a multi-file torrent to download. The TUI is untouched, and an add without `files` takes the same path as before.

- **Engine.** `add()` takes an optional selection and keeps it in the registration, so a network rebuild re-attaches with it. With a selection the torrent is added with `deselect: true` and the chosen files are selected on `metadata` (out-of-range indices are dropped, and a list naming no real file falls back to everything). Changing it in place deselects the unwanted files first, then selects the wanted ones, because deselecting a file also drops the piece it shares with a neighbour. A torrent attached without `deselect` that hasn't finished checking is re-attached, since the startup check would re-select every missing piece. A partial torrent never emits `done`, so it finishes on the `idle` after its last chosen file. `stats()` reports the chosen bytes, so progress, ETA and `queue.json`'s `totalBytes` follow the selection. `filePaths()` lists only chosen files, so playlists skip the stubs of skipped ones.
- **webtorrent quirk.** `file.downloaded` subtracts a whole piece from a file that ends exactly on a piece boundary, so a done file is counted at its full length.
- **Queue.** `selectedFiles` on queue items and history entries. `selectFiles()` changes a download in flight or just saves the choice for a paused one. It refuses finished torrents.
- **serve.** `files` on `/add` (400 `invalid files` for anything but non-negative integers), `GET /files/<id>`, the `select-files` control action, and `features` on `/health`.

### Testing

- `engine.selection.test.ts`: option passing, select order, the re-attach rule, finishing on `idle`, an empty selection never finishing, and the selection-relative numbers.
- `queue.selection.test.ts`: persistence, restore, history carry-over, re-seeding with the selection, refusals.
- `serve.test.ts`: the new routes and their errors.
- `npm run verify:file-selection` runs 2 real webtorrent clients on loopback over a 3-file torrent with piece boundaries inside the files. It checks that a partial selection finishes, the skipped middle file stays incomplete, a restart keeps the selection, and widening it fetches the rest.

### Checklist

- [x] `npm run typecheck` is clean
- [x] `npm test` passes (556)
- [x] New logic has a test
- [x] No key added
- [x] No `Store` field added
- [x] No OS-specific code
- [x] One concern, with a Conventional Commits title

## If it's declined

Keep `engine/patches` and rebase it at each pin bump (`bump-engine.sh` stops when it no longer applies, and `upstream-watch.sh` tries it on each new torlink and notifies). In-app torlink updates are not offered until then, and new torlink versions ship with Downlink releases. Publishing a fork to npm would bring in-app updates back, but the owner would then publish every release.
