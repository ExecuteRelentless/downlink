# Music Feature Plan

## Goal

Let users paste a Spotify link (track, album, playlist, or artist) inside Downlink's main window, resolve the track list from Spotify's public unauthenticated web pages (no Spotify account or API keys), match each track on YouTube, download the audio with a bundled universal `yt-dlp`, and write properly tagged `.m4a` (default, stream-copied without re-encoding when possible) or `.mp3` files with embedded cover art using a bundled LGPL `ffmpeg`.

v1 stays lean: no playlist subscriptions, no scheduled polling, and no automatic downloading of new releases.

---

## Live Findings (verified 2026-12-15)

### 1. Spotify Public Pages (Unauthenticated)

Verified live against `open.spotify.com`:

- **Embed page (`https://open.spotify.com/embed/{type}/{id}`)**
  - Contains `<script id="__NEXT_DATA__" type="application/json">`.
  - `props.pageProps.state.data.entity` provides:
    - `track`: `title`, `artists[].name`, `duration` (ms), `releaseDate.isoString`, `visualIdentity.image[]` (up to 640×640). Note: `embed/track` omits album name and track number.
    - `album`: `title` (album), `subtitle` (artist), `trackList[]` (`uri`, `title`, `subtitle`, `duration`), `visualIdentity.image[]`.
    - `playlist`: `title`, `subtitle` / `authors`, `visualIdentity.image[]` / `coverArt.sources[]`, and `trackList[]` up to **100 tracks** (omits per-track album name).
    - `artist`: `title` (artist name), `trackList[]` (up to 10 top tracks), `visualIdentity.image[]`.
  - `props.pageProps.state.settings.session.accessToken` provides a short-lived **anonymous bearer token**.
- **Web player page (`https://open.spotify.com/{type}/{id}` with standard Chrome/non-Safari UA)**
  - Contains `<script id="initialState" type="text/plain">` (base64-encoded JSON) and OpenGraph `<meta property="og:*">` tags.
  - `track`: `albumOfTrack.name`, `albumOfTrack.coverArt.sources[]`, `trackNumber`, `firstArtist` / `otherArtists`, `duration.totalMilliseconds`, plus `og:description` (`"Artist · Album · Song · Year"`).
  - `album`: `name`, `artists.items[]`, `date.year`, `coverArt.sources[]`, `tracksV2.totalCount`, `tracksV2.items[]` (with `trackNumber`, `discNumber`, `duration.totalMilliseconds`, `artists`).
  - `playlist`: `name`, `content.totalCount`, `content.items[]` (initial 30 items with `pagingInfo.nextOffset`).
  - `artist`: `profile.name`, `visuals.avatarImage.sources[]`, `discography.topTracks.items[]`.
- **Pagination for long playlists (> 100 tracks) and rich per-track playlist metadata**
  - `api.spotify.com/v1` returns HTTP 429 for anonymous embed tokens.
  - `POST https://api-partner.spotify.com/pathfinder/v1/query` with `Authorization: Bearer <embed accessToken>` and `operationName: "fetchPlaylistContents"` (`persistedQuery.sha256Hash: "19ff1327c29e99c208c86d7a9d8f1929cfdf3d3202a0ff4253c821f1901aa94d"`, `offset`, `limit: 100`) returns 100 tracks per page with full `albumOfTrack.name`, `coverArt.sources[]`, `trackNumber`, `discNumber`, `trackDuration.totalMilliseconds`, `artists`, and `totalCount`.
  - **Resilience & clear errors:**
    - Fetch `embed` page (for collection + anonymous token) and `open.spotify.com` main page (for track album/year/trackNumber and album year/track numbers).
    - For playlists, paginate `fetchPlaylistContents` in pages of 100 using the anonymous token so long playlists (150, 500, 1,000+ tracks) resolve completely with album names and cover art. If Pathfinder fails (e.g. persisted query hash rotation), fall back to the `embed` page's `trackList` (up to 100 tracks) and attach a warning note if `totalCount > trackList.count`.
    - If neither `__NEXT_DATA__` nor `initialState` is present or expected fields are missing, return a clear error explaining that Spotify's public page format may have changed.

### 2. YouTube Search, Matching & `yt-dlp`

- **Binary:** Official `yt-dlp_macos` universal binary (`x86_64` + `arm64`, ~36 MB) from `yt-dlp/yt-dlp` GitHub releases, pinned by version and SHA-256.
- **JS Runtime:** Modern YouTube extraction requires a JS runtime for n-challenge solving. Passing `--no-js-runtimes --js-runtimes "node:<bundled Helpers/node>"` uses Downlink's already-bundled Node 24 universal binary with zero extra dependencies on a clean Mac.
- **Search:** `yt-dlp --dump-json --flat-playlist --no-playlist "ytsearch8:<artist> <title>"` returns candidate JSON lines with `id`, `title`, `duration`, `channel`, `uploader`, `url` without downloading media.
- **Download:** `yt-dlp --no-playlist --no-js-runtimes --js-runtimes "node:<node>" --ffmpeg-location <ffmpeg-dir> --newline -f "bestaudio[ext=m4a]/bestaudio" -o "<staging>/%(id)s.%(ext)s" "<youtube-url>"`.

### 3. Tagging & Audio Format (`ffmpeg`)

- **License-clean LGPL build:** Built from pinned, SHA-256-verified official source tarballs:
  - FFmpeg 8.1.4 (`--disable-gpl --disable-nonfree --disable-version3 --disable-shared --enable-static --enable-zlib --enable-audiotoolbox --enable-libmp3lame`, `--disable-everything` with explicit audio + cover-art demuxers/decoders/encoders/muxers/filters)
  - LAME 3.100 (LGPLv2.1, static)
  - Compiled for both `arm64` and `x86_64` (`--disable-x86asm` for zero external assembler deps) and merged with `lipo` + `strip -x`.
  - Universal binary size: **~9.7 MB**, linking only Apple system frameworks (`AudioToolbox`, `CoreFoundation`, `CoreVideo`, `CoreMedia`, `libSystem.B`, `libz`).
- **Tagging:**
  - **M4A (default):** When downloaded audio is already M4A/AAC, `-c:a copy` (zero re-encoding); otherwise encodes AAC (`aac` / `aac_at`) into `ipod` container with `-movflags +faststart`.
  - **MP3 (Settings option):** Transcodes with `-c:a libmp3lame -q:a 0 -id3v2_version 3`.
  - **Tags written:** `title`, `artist`, `album_artist`, `album`, `track`, `date` (year), plus `-disposition:v:0 attached_pic` for cover art (copied without re-encoding when JPEG/PNG, or converted to MJPEG if WebP).

---

## Architecture & Decisions

### D1. Spotify Parsing & Pagination (`SpotifyLink`, `SpotifyParser`, `SpotifyClient`)

- **URL parsing (`SpotifyLink.parse(_:)`):** Pure parser supporting `https://open.spotify.com/...`, `open.spotify.com/...` (with or without `/intl-xx/` locale prefix, query params), and `spotify:{track|album|playlist|artist}:{id}`. Rejects unsupported/malformed links with clear messages.
- **Metadata models (`SpotifyTrack`, `SpotifyCollection`):** Value types (`Sendable`, `Equatable`, `Codable`) carrying `id`, `title`, `artists`, `primaryArtist`, `album`, `trackNumber`, `discNumber`, `year`, `durationSeconds`, `coverArtURL`.
- **Artist links:** Resolve the artist's top tracks from Spotify's public artist page (up to 10 tracks on `embed/artist/{id}` with `initialState` fallback).

### D2. YouTube Matching (`YouTubeMatcher`)

- Pure scoring function over `YouTubeCandidate`s (`id`, `title`, `channel`, `uploader`, `durationSeconds`, `url`) for a target `SpotifyTrack`:
  - **Duration filter (strict):** Reject candidates missing duration or whose duration differs by more than `max(30s, 35% of target duration)`. (Immediately rejects 1-hour loops, short clips, previews.)
  - **Score components:**
    1. **Duration closeness:** Strong reward for small `|candidate.duration - target.duration|` (within ±2 s gets top marks; drops linearly out to the rejection cutoff).
    2. **"Topic" / official audio bonus:** Channel or uploader ending in ` - Topic` (case-insensitive) or matching the primary artist / VEVO; title/channel containing `"Official Audio"` or `"Provided to YouTube"` gets a clear boost.
    3. **Title & artist match:** Normalized token overlap between `title`/`channel` and target `title`/`primaryArtist`.
    4. **Penalties:** Penalize `"cover"`, `"live"`, `"remix"`, `"reaction"`, `"karaoke"`, `"instrumental"`, `"slowed"`, `"reverb"`, `"nightcore"`, `"8d audio"`, `"lyric video"`, `"music video"`, `"sped up"`, `"1 hour"` unless the Spotify track title itself contains that term.
  - Returns `.matched(YouTubeCandidate)` or `.noMatch` (rendered as the explicit `"No match found"` state).

### D3. Output Paths & Drive Handling (`MusicPath`, `StagingPlanner`, `Relocator`)

- **Default root:** `<downloadDir>/Music` (`~/Downloads/Downlink/Music` by default), or `<chosenDestination>` when the user picks a specific folder in Music view.
- **Track file layout (`MusicPlacement`):**
  - **Playlist link:** `<musicRoot>/<sanitisedPlaylist>/<Artist> - <Title>.<ext>`
  - **Album link:** `<musicRoot>/<sanitisedAlbum>/<NN> - <Title>.<ext>` (`NN` = zero-padded real track number when known)
  - **Artist link:** `<musicRoot>/<sanitisedArtist>/<Artist> - <Title>.<ext>`
  - **Single track link:** `<musicRoot>/<Artist> - <Title>.<ext>` directly in `<musicRoot>`
- **Sanitisation:** Strips `/` and `\`, control characters, and FAT/exFAT-reserved `<>:"|?*`, truncates by UTF-8 byte length (`<= 255` UTF-8 bytes on `Character` boundaries, leaving room for prefixes, `" N"` duplicate suffixes, and file extensions), prevents `..` traversal, and avoids overwriting an existing file (`"Title 2.m4a"`).
- **Drive & staging reuse:** Reuses `DestinationClassifier`, `WriteProbe`, and `DestinationChecks` (read-only/NTFS refusal, free-space check with 200 MB headroom, unreachable drive handling). Temp download (`yt-dlp`) and tagging (`ffmpeg`) happen in `<stateRoot>/music-staging/<id>/` so partial/untagged files never appear in the user's Music folder or trigger cloud-drive sync churn, then atomically move via `Relocator.move(_:to:)` into the final path!

### D4. Transfer List Integration & Persistence (`MusicItem`, `MusicManager`, `TransferRow`)

- Each queued/active/finished/failed/no-match track is a `MusicItem` persisted atomically to `<stateRoot>/music-queue.json`, and projected into `[TransferRow]` alongside torrent rows in `AppModel.transfers`.
- **Row representation:**
  - `TransferRow` adds `kind: TransferKind` (`.torrent` | `.music(MusicRowInfo)`).
  - `MusicRowInfo` carries `artist`, `album`, `trackNumber`, `year`, `format` (`m4a`/`mp3`), `stage` (`queued`, `searching`, `downloading`, `tagging`, `finished`, `noMatch`, `cancelled`, `failed`, `missing`), `outputPath`, `youtubeURL`, `coverArtURL`.
  - `TransferState` stays intact for torrents (`downloading`, `queued`, `paused`, `failed`, `seeding`, `finished`, `missing`, `unknown`), mapping music stages cleanly:
    - `queued` -> `.queued`
    - `searching` / `downloading` / `tagging` -> `.downloading`
    - `cancelled` -> `.paused`
    - `noMatch` / `failed` -> `.failed` (with explicit `"No match found"` status line & retry button!)
    - `finished` -> `.finished` (or `.missing` if output file moved/deleted on disk)
- **Filter bar:** Adds `.music` (`"Music"`) filter to `TransferFilter` (`All`, `Active`, `Downloading`, `Sharing`, `Paused`, `Finished`, `Error`, `Music`). To prevent horizontal crowding at the 520 pt minimum window width, the filter buttons sit in an unobtrusive horizontal scroll / compact layout.
- **Row actions:**
  - Active music track: **Cancel** (cancels process, marks `.cancelled`/`.paused`, removes staging files), **Reveal in Finder** (disabled or reveals target folder until finished).
  - `noMatch` / `failed` / `cancelled`: **Retry** (re-runs search/download/tag), **Remove From List**.
  - `finished`: **Open** (opens `.m4a`/`.mp3`), **Quick Look** (Space / ⌘Y), **Reveal in Finder** (⌘R, selects the exact audio file), **Remove From List**, **Remove and Delete Files…**.
- **Concurrency:** Bounded worker pool of up to **3** concurrent track pipelines (`searching` -> `downloading` -> `tagging`), cancellable per-track or via `AppModel.shutdown()`.

### D5. `yt-dlp` Self-Updater & `upstream-watch.sh`

- **Bundled vs Updated `yt-dlp`:**
  - Mirrors `EngineStore` / `EngineResolver` / `UpdateInstaller`:
  - `YtDlpStore` manages `<stateRoot>/yt-dlp-updates/<version>/yt-dlp` + `yt-dlp.json` manifest + `rejected.json` + `.staging-<uuid>`.
  - `YtDlpResolver` picks the newest verified update > bundled version (or falls back to bundled `Contents/Helpers/yt-dlp` if an update fails its self-test or runtime check).
  - `YtDlpUpdateCheck` queries `https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest` (24h cadence + manual "Check Now" in Settings > Music).
  - `YtDlpUpdateInstaller` downloads `yt-dlp_macos` and `SHA2-256SUMS` from the release assets into staging, verifies SHA-256 before executing, runs self-test (`--version` prints expected tag and `--dump-json --flat-playlist` or `--help` succeeds), promotes atomically, and persists rejections on failure.
  - Developer env overrides: `DOWNLINK_YTDLP` and `DOWNLINK_FFMPEG` (analogous to `DOWNLINK_NODE` / `DOWNLINK_ENGINE`).
- **`scripts/upstream-watch.sh`:**
  - Also checks `yt-dlp/yt-dlp` latest release tag vs `YTDLP_VERSION` in `engine/versions.env`; when newer, downloads `yt-dlp_macos` + `SHA2-256SUMS` into `$TMP`, verifies SHA-256, runs `DOWNLINK_YTDLP=... swift test --filter Music` (reusing `tests_pass`), and notifies via `osascript` if ready or failing.

### D6. UI & Craft (Skills Applied)

- **`write-swift`**: Value-type models (`struct`/`enum`), `TransferList`/`TransferQuery`/`TransferText`/`TransferActions` pure functions, bounded structured concurrency (`TaskGroup` / queue loop), Swift Testing (`@Suite`, `@Test(arguments:)`, `#expect`, `try #require`), Swift 6 strict concurrency.
- **`emil-design-eng` & `apple-design`**:
  - `MusicView` embedded in `MainView` via `MainWindowState.mainMode` (`.transfers | .search | .music`).
  - Subtle press feedback on primary buttons, calm Transmission-style hierarchy, fixed 56×56 artwork container (zero layout shift while cover art loads), single-line legal notice: `"Download only music you have the rights to."`
  - `SettingsView`: Music section with Output Format picker (`M4A (AAC, no re-encode when possible)` / `MP3`), current `yt-dlp` + `ffmpeg` versions, `Check Now`, and `Revert to Built-In` (when an updated `yt-dlp` is active).
- **`animate` / `interrupt-ui` / `choreograph`**:
  - Progress bars use the existing `.easeOut(duration: 0.35)` width animation and respect `@Environment(\.accessibilityReduceMotion)`.
  - View switches in `MainView` (`.transfers` / `.search` / `.music`) are instant (keyboard/toolbar initiated high-frequency action).
  - State transitions in `MusicView` (fetched collection header & list) use interruptible opacity/subtle transitions gated by `accessibilityReduceMotion` so rapid link entry or cancellation never jumps or blocks clicks.
- **`break-ui`**:
  - Stress-test `MusicView`, `TransferRowView`, and `InspectorView` with worst-case data: very long track/artist/album names, non-Latin scripts (CJK, Arabic RTL, Vietnamese stacked diacritics), ZWJ emoji, 0 tracks, 1 track, 1,000-track playlist, and missing/404 cover art; fix every truncation, overflow, alignment, or performance issue discovered.

---

## Sensible Defaults (Headless Run)

1. **Artist links:** Supported by resolving top tracks (up to 10) from the public artist page.
2. **YouTube search count:** `ytsearch8:<artist> <title>` (balances accuracy and speed).
3. **Duration tolerance:** Reject matches whose duration differs from Spotify's by more than `max(30s, 35%)`.
4. **Concurrent track downloads:** Max 3 tracks concurrently.
5. **Default filename format:** Flat collection folders under `<musicRoot>/` (`<Playlist>/<Artist> - <Title>.<ext>`, `<Album>/<NN> - <Title>.<ext>`, `<Artist>/<Artist> - <Title>.<ext>`, or `<Artist> - <Title>.<ext>` directly for single tracks).
6. **FFmpeg build strategy:** Build LGPLv2.1 static universal `ffmpeg` (`arm64` + `x86_64`, with `libmp3lame` and `AudioToolbox`) from pinned SHA-256-verified source tarballs (`ffmpeg-8.1.4.tar.xz` and `lame-3.100.tar.gz`) in `scripts/make-music-tools.sh`, cached by input hash in `~/Library/Caches/Downlink/build/music-tools/`.

---

## Vertical Slices (TDD)

1. **Pure Kit models & parsers (Red -> Green):** `SpotifyLink`, `SpotifyMetadata`, `SpotifyParser` (HTML `__NEXT_DATA__`, `initialState`, `og:description`, Pathfinder JSON), `YouTubeMatcher`, `MusicPath`, `FFmpegCommand` — all tested with fixtures only, zero network.
2. **Bundling & Notices:** `engine/versions.env` pins, `scripts/make-music-tools.sh`, `BundleKit` notices integration, `scripts/build-app.sh`, `scripts/make-release.sh` (universal smoke check for `yt-dlp` + `ffmpeg` on both slices).
3. **`yt-dlp` updater & `upstream-watch.sh`:** `YtDlpVersion`, `YtDlpStore`, `YtDlpResolver`, `YtDlpUpdateCheck`, `YtDlpUpdateInstaller`, plus `upstream-watch.sh` tests.
4. **Music execution & `AppModel` integration:** `MusicRunner` (yt-dlp + ffmpeg), `MusicQueueStore`, `MusicManager`, `TransferRow`/`TransferFilter`/`TransferText`/`TransferActions` updates, `AppModel` wiring, `Settings.musicFormat`.
5. **SwiftUI views:** `MainWindowState.mainMode`, `TransferToolbar`, `FilterBar`, `MusicView`, `TransferRowView`, `InspectorView`, `SettingsView`, `TransferCommands`, `MenuBarMenu`.
6. **`break-ui` stress pass & live smoke test:** Feed worst-case fixture data (including 1,000 tracks) to the UI & query/list paths, fix any breaks, run the opt-in live CC track smoke test (`DOWNLINK_MUSIC_NETWORK_TESTS=1`), and verify `make-release.sh` DMG size impact.
