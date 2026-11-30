# Downlink self-update plan

## Goal

A user downloads Downlink once (1.2.0 or later) and gets later releases from GitHub inside the app. The app checks daily, shows what is new, downloads the release DMG, verifies it against a key only the owner holds, replaces itself and reopens. Nothing is installed without the user clicking Install and then Restart to Update. The torlink engine updater stays as it is.

This replaces the "Auto-update of the app itself (Sparkle)" line under Out of scope in `docs/bundle-plan.md`.

## Findings (checked 2026-11-30)

- `/usr/bin/openssl` is LibreSSL 3.3.6, which has no Ed25519, so signing must be done in Swift with CryptoKit.
- `https://github.com/ExecuteRelentless/downlink/releases/latest/download/<asset>` answers 302 to the newest non-draft, non-prerelease release's asset, then to `release-assets.githubusercontent.com`. A missing asset ends in 404. This path is not the REST API, so the 60/h limit does not apply.
- `/Applications` is `root:admin drwxrwxr-x`. The installed app is user-owned, ad-hoc signed (`flags=0x2(adhoc)`, no team), and carries `com.apple.quarantine` from Safari.
- `build-app.sh` copies only the `Downlink` binary into the bundle, so DownlinkKit cannot carry SwiftPM resources. The swap script must be a Swift string constant.
- `AppModel.swift` is 1460 lines. The updater gets its own type.
- The torlink check runs only after the engine is ready. The app check must not depend on the engine, because an app update is the fix for a damaged bundle.

## Decisions

### D1. Built-in updater, not Sparkle 2

- **No-deps rule.** Sparkle ships through SwiftPM as a prebuilt binary XCFramework. `build-app.sh` would have to embed `Sparkle.framework`, add an rpath, and re-sign its nested Autoupdate, Updater.app and XPC services ad-hoc, inside-out, with no Xcode project.
- **No trust advantage here.** Without Developer ID, Sparkle relies on its EdDSA signature alone, which is the same Ed25519 check CryptoKit gives us in about 30 lines.
- **Same macOS limits.** Sparkle clears quarantine on what it installs and swaps the bundle from a helper, as we will. With an ad-hoc host there is no Team ID, so the App Management question (see Risks) is identical.
- **Hosting.** Sparkle needs an appcast XML and `generate_appcast`. Our signed JSON manifest as a release asset does the same job.
- **UI.** Sparkle brings its own windows. The owner wants a quiet banner that reads differently from the torlink update button.
- **Cost of building it.** About 600 lines of Swift and a 40-line sh script, on patterns already in the repo (`UpdateCheck`, `SemVer`, `ProcessRunner`, `EngineStore` staging). We own security-critical code, so it stays small and every decision point is a tested seam.
- **Caveat.** The Sparkle points are from its documentation as I remember it. I did not re-read it today.

### D2. Discovery by a signed manifest asset, not the Releases API

- **Feed.** `https://github.com/ExecuteRelentless/downlink/releases/latest/download/update.json`.
- **Why.** One request, no rate limit, no GitHub JSON to parse, drafts and prereleases skipped by GitHub. The version, size, hash, minimum macOS and release notes are all inside the signature, so they are checked before the 68 MB download starts.
- **DMG URL.** Built by the app, never read from the manifest: `https://github.com/ExecuteRelentless/downlink/releases/download/v<version>/<dmg.name>`.
- **Cost.** Notes are fixed when the release is built. A later edit on GitHub does not reach the app.
- **Rehearsal override.** `DOWNLINK_UPDATE_BASE=<https or file URL>` makes the app read `<base>/update.json` and `<base>/<dmg.name>`. The signature check stays on, so this is not a bypass.

### D3. Two clicks: Install, then Restart to Update

- **Install** downloads and verifies in the background while the app stays usable.
- **Restart to Update** stages the new bundle (about 10 s), quits and swaps.
- The staged copy exists for seconds only, so LaunchServices never sees two Downlinks for long.
- No install-on-quit, no silent installs, no "skip this version".

### D4. `AppUpdater` is a separate type

`@MainActor @Observable final class AppUpdater` in DownlinkKit, held as `AppModel.appUpdater`, with every side effect injected as a `@Sendable` closure, like `registryFetch`.

### D5. Off for development builds

The updater is off (items disabled, reason shown in Settings) when any of these holds:
- there is no `.app` bundle (`swift run`);
- the bundle id is not `com.executerelentless.downlink`;
- `UpdateTrust.publicKeys` is empty.

## Trust model

**Key**
- Ed25519, `Curve25519.Signing` from CryptoKit.
- The private key is 32 raw bytes, stored hex-encoded in the owner's login keychain as generic password service `downlink-update-signing-key`. It is never in the repo.
- The public key is base64 in `UpdateTrust.publicKeys: [String]`. An array allows rotation: ship a release, signed by the old key, that trusts both.

**Envelope (`update.json`)**

```json
{ "payload": "<base64 of the manifest JSON bytes>", "signature": "<base64 Ed25519 over those exact bytes>" }
```

Signing the exact bytes avoids JSON canonicalisation.

**Manifest (the payload)**

```json
{ "schema": 1, "version": "1.2.1", "build": "1", "minOS": "15.0",
  "dmg": { "name": "Downlink-1.2.1.dmg", "size": 68557096, "sha256": "<hex>" },
  "notes": "markdown, optional" }
```

**Checks, in order; any failure changes nothing on disk outside `app-updates/`**

1. Envelope is at most 256 KB, fetched over https (redirects to non-https refused, final URL scheme checked), with an ephemeral session, no cookies, User-Agent `Downlink-mac`.
2. Signature is valid under one trusted key. Only then is the payload decoded.
3. `schema == 1`. `version` parses and is strictly greater than the running version. Equal is up to date; lower is ignored.
4. `dmg.name == "Downlink-<version>.dmg"`, and `size` is between 1 MB and 1 GB.
5. `minOS` is at or below this Mac's macOS. Otherwise say so and stop.
6. Download to `app-updates/<name>.part`. Abort if more than `size` bytes arrive. Then exact size and streamed SHA-256 must match. A mismatch deletes the file.
7. Only now mount the DMG, so `hdiutil` never parses unverified bytes.
8. In the mounted image, `Downlink.app` is a real directory (not a symlink), its `CFBundleIdentifier` is ours, its `CFBundleShortVersionString` equals `version`, and `codesign --verify --deep --strict` passes. The codesign check is for a broken build, not for trust.

**What this covers and does not**
- A stolen GitHub login alone cannot push an update. It needs the keychain key too.
- Replaying an old manifest cannot downgrade anyone. It can hide a newer release (a freeze); accepted.
- A lost key means existing users must download by hand once more. `make-update-key.sh` tells the owner to keep a copy in a password manager.
- ATS is on, since `Info.plist` has no exceptions. No host pinning, because GitHub's asset host changes; integrity comes from the signature.

**Limits and offline**
- At most one automatic check per 24 h, plus on demand.
- Offline, 404, 429 or a timeout: an automatic check stays silent, a manual one says it could not check.
- The last verified envelope is cached as `app-updates/update.json` and re-verified at launch, so the offer survives relaunches without trusting UserDefaults.

## Update flow

State lives in `~/Library/Application Support/<bundle id>/app-updates/`: `update.json`, `Downlink-<v>.dmg`, `.part`, `mount-<uuid>/`, `swap.sh`, `install-result`, `install.log`.

**1. Check**
- When: at launch (independent of the engine) and on `didBecomeActive`, if the toggle is on and 24 h have passed; and from Check for Updates….
- Result: up to date, an offer, needs a newer macOS, or could not check.

**2. Install click**
- `InstallPlan` runs first and can refuse (see below).
- Download with progress and Cancel, then verify. A DMG already present with the right size and hash is reused.
- Phase becomes ready.

**3. Restart to Update click**
- If `activeDownloadCount > 0`, ask once: "Restart Downlink to update?" / "Downloads pause and pick up when Downlink reopens." Restart / Cancel. The text comes from one pure `QuitPrompt` shared with the existing quit alert.
- Stage:
  - `hdiutil attach -nobrowse -readonly -noautoopen -mountpoint <app-updates/mount-uuid> <dmg>`;
  - check 8 above;
  - `ditto` the app to `<bundle parent>/.Downlink-update-<uuid>.noindex/<current bundle name>`, a sibling so it is on the same volume;
  - `xattr -dr com.apple.quarantine` on the staged copy (normally a no-op);
  - `hdiutil detach`, with `-force` on retry, always.
- Do not strict-verify the staged copy. Under an iCloud-synced folder the file provider tags it and `--strict` fails, the same issue `build-app.sh` documents.
- Write `swap.sh`, spawn it detached (`Process`, stdio to `install.log`, not awaited), then `NSApp.terminate`.
- `applicationShouldTerminate` skips its own alert when the restart was already confirmed. The helper is spawned before `model.shutdown()`, so the 6 s `_exit` fallback is covered too.

**4. `swap.sh`**

Arguments: pid, engine pid file, target, stage dir, result file, version, open command.

1. Wait up to 30 s for the pid to exit, then up to 10 s for the engine pid. If the app is still running, write `failed step=wait`, remove the stage dir and exit. It never kills anything.
2. `mv target stage/previous.app`. On failure, write `failed step=aside` with mv's message, clean up and reopen the old app.
3. `mv stage/<name> target`. On failure, or if `target/Contents/MacOS/Downlink` is not executable, move `previous.app` back, write `failed step=in` and reopen the old app.
4. `rm -rf` the stage dir (a failure here is not fatal), write `installed version=<v>`, and run the open command (`/usr/bin/open <target>`).

Both moves are same-directory renames. For a few milliseconds no app is at the path; accepted.

**5. Next launch**
- Read and delete `install-result`.
- Installed and the version matches: notice "Downlink is now 1.2.1."
- Failed: a banner with the reason, Try Again, and Open Disk Image. Open Disk Image opens the verified DMG in Finder for a drag install; because the DMG is not quarantined, that copy opens without Gatekeeper.
- Sweep stale `.Downlink-update-*.noindex` siblings, `mount-*` (detach first) and `.part` files.

**`InstallPlan` refusals (pure, plain words, each with a Get the Newest Downlink link)**
- Translocated or on a disk image: reuse `InstallLocation` and the `InstallCheck` wording.
- Parent folder not writable (standard account with the app in `/Applications`, or a read-only volume).
- Less than 700 MB free on the bundle's volume.
- Development build (D5).

The target is always the running bundle's own path, so a renamed app keeps its name.

**Quarantine**
- The app is unsandboxed and does not set `LSFileQuarantineEnabled`, so files its URLSession writes carry no `com.apple.quarantine`. The engine updater already relies on this.
- The updated app therefore opens with no Gatekeeper prompt.
- This is reasoned, not tested here. Gate A confirms it.

**Privacy grants (TCC)**
- An ad-hoc signature's designated requirement is its cdhash, which changes with every build.
- After each app update macOS will probably ask again for the Downloads folder and local network. The update sheet and README say so.
- A stable self-signed code-signing identity would give a requirement of identifier plus certificate hash, which should keep the grants.
- It is not in this plan. It adds a second secret, changes the signing in `build-app.sh`, and is untested on macOS 15 to 27 with an untrusted certificate. See Owner decisions.

## UI

All app-update copy says "Downlink". All engine copy keeps "torlink".

- **App menu.** "Check for Updates…" via `CommandGroup(after: .appInfo)` in `TransferCommands`.
- **Menu bar menu.** "Check for Updates…" above Quit; "Update to Downlink 1.2.1…" replaces it when an offer exists.
- **Banner.** `AppUpdateBanner` at the top of `RootView`, so it shows in search, setup and engine-failed states too. It follows the phase and uses the `Banners.swift` strip style:
  - "Downlink 1.2.1 is available." with What's New, Install, Later;
  - "Downloading Downlink 1.2.1… 23 of 68 MB" with Cancel;
  - "Downlink 1.2.1 is ready." with Restart to Update, Later;
  - the failure line with Try Again.
  - Later hides it until the next launch or daily check.
- **Sheet (What's New).**
  - Title "Downlink 1.2.1 is available", then "You have 1.2.0."
  - Notes in a scroll view. A pure `ReleaseNotes.display` turns "- " into bullets, drops heading marks and renders inline markdown. With no notes, a link to the release page.
  - One secondary line: "After updating, macOS may ask again for access to your Downloads folder and local network."
  - Later / Install, then a progress bar, then "Preparing…", then Restart to Update.
- **Manual check results.**
  - Alert "Downlink is up to date" / "You have Downlink 1.2.0, the newest version."
  - Alert "Couldn't check for updates" / "Check your internet connection and try again."
- **Settings.** A new section above the engine section:
  - "Downlink 1.2.0";
  - toggle "Check for Downlink updates automatically" (on by default, key `autoCheckAppUpdates`);
  - Check for Updates… and a last-checked caption.
  - The engine section is unchanged.
- **Error copy (pure `AppUpdateText`).**
  - "The download was incomplete or changed, so nothing was installed. Try again."
  - "This update couldn't be verified, so Downlink didn't install it."
  - "Downlink 1.3.0 needs macOS 16 or later."
  - "macOS stopped Downlink from replacing itself. Turn on Downlink in System Settings > Privacy & Security > App Management, then try again, or open the disk image and drag Downlink to Applications." Used for `step=aside` with "Operation not permitted".

## Release pipeline

**`bundletool` (BundleKit, CryptoKit) gains two subcommands**
- `update-keygen` prints the private key (hex) and the public key (base64).
- `update-sign --dmg <path> --version <v> --build <b> --min-os <v> [--notes <file>] --out <update.json>` reads the private key hex on stdin, computes size and SHA-256, writes the envelope, then verifies it with DownlinkKit's own verifier against `UpdateTrust.publicKeys`. It fails if the app would not trust it.

**`scripts/make-update-key.sh` (one-time, owner-approved, run by the coordinator)**
- Refuses if the keychain item exists.
- Runs `update-keygen` and stores the private key through `security -i` on stdin, so the key never appears in argv.
- Prints the public key line to paste into `UpdateTrust.swift`, and a reminder to back the key up.
- `DOWNLINK_UPDATE_KEY_FILE=<path outside the repo>` is the alternative store.

**`scripts/make-release.sh`**
- New optional `--notes-file <path>`.
- After the DMG and `.sha256`, for the universal build only: read the key (`security find-generic-password -s downlink-update-signing-key -w`, or the key file), pipe it to `update-sign`, and write `build.nosync/update.json`.
- No key: stop with instructions.
- The printed command becomes:

  `gh release create v$APP_VERSION "build.nosync/$name.dmg" "build.nosync/$name.dmg.sha256" "build.nosync/update.json" --notes-file <path> --repo ExecuteRelentless/downlink`

- Every release must bump `APP_VERSION`.

## README

- **Updating Downlink (users).** Daily check, one request to github.com that sends nothing about you. Settings toggle. Install, then Restart to Update; downloads resume. Every update is checked against the developer's signing key. macOS may ask again for Downloads and local network. If macOS blocks the replacement, the App Management steps or the disk image.
- **Versions 1.1.0 and earlier have no updater.** Download 1.2.0 by hand once (the usual Open Anyway steps). After that, updates arrive in the app with no Gatekeeper steps. The 1.2.0 release notes say this too.
- **Maintainer steps.** One-time key script and backup; bump `versions.env`; write the notes; `make-release.sh --notes-file`; run the printed command; key rotation; rehearsal with `DOWNLINK_UPDATE_BASE`.
- **Small edits.** Install paragraph and `Support/How to open.txt`: in-app updates do not repeat the Open Anyway steps. Where things live: `app-updates/`. Testing: the new seams.

## Seams

| Seam | Catches | Misses |
|---|---|---|
| `SignedUpdate.verify`, with a keypair generated in the test | valid signature, one flipped payload byte, wrong key, second trusted key, bad base64, oversize, unknown schema, unknown fields ignored | key handling in the keychain |
| `AppUpdateCheck.evaluate`, pure | newer, equal, older (downgrade), bad dmg name, size bounds, minOS gate, due-after-24h, toggle off | GitHub's redirect behaviour |
| `DownloadVerifier` on temp files | short file, long file, wrong hash, `.part` removed, cached DMG reused | real network stalls |
| `InstallPlan`, pure | each refusal, target keeps a renamed bundle's name, sibling stage path | real volume flags |
| `AppUpdateStager` with a fake command runner and a fake mount dir | command order and flags, symlinked app refused, id or version mismatch, detach on every failure path | real `hdiutil`; opt-in tier `DOWNLINK_DMG_TESTS=1` mounts a 1 MB image at a temp mountpoint |
| `swap.sh` on temp dirs with a stub open command | swap, rollback when move-in fails, untouched when move-aside fails (parent chmod 555), still-running pid leaves everything alone, names with spaces, quotes and parentheses, result file contents | App Management, real relaunch |
| Detached launcher | the child does not inherit a pipe's write end (the engine lifeline), and survives without being awaited | parent actually exiting |
| `AppUpdater` with fakes | the phase machine, cancel, Later, errors keep the offer, cached-envelope re-verify, result file to notice or banner, disabled cases | SwiftUI rendering |
| BundleKit `update-sign` | round trip through the DownlinkKit verifier, refuses an untrusted key | `security` CLI |

No network in tests. Nothing under `/Applications`, no real keychain, no `/usr/bin/open`.

## Vertical slices

1. **Manifest and signature.** `UpdateManifest`, `SignedUpdate`, `UpdateTrust` (empty key list), BundleKit signing, the two `bundletool` subcommands. Verify: `swift test --filter AppUpdateManifest`, `--filter UpdateSigning`.
2. **Check.** `AppUpdateCheck`, feed URLs, the https-only fetch, Settings keys, `AppEnvironment` additions (`appBundle`, `appVersion`, `appUpdates`, `updateBase`). Verify: `swift test --filter AppUpdateCheck`.
3. **Download and verify.** Verify: `swift test --filter AppUpdateDownload`.
4. **Plan and stage.** `InstallPlan`, `AppUpdateStager`. Verify: the filtered tests, plus the opt-in DMG tier once.
5. **Swap.** The `swap.sh` constant, the detached launcher, result file, launch sweep. Verify: `swift test --filter BundleSwap`; `pgrep -fl swap.sh` prints nothing afterwards.
6. **`AppUpdater`** wired into `AppModel`, plus `QuitPrompt`. Verify: `swift test`, the whole suite.
7. **UI.** Banner, sheet, menus, Settings, `AppDelegate` terminate path. Verify: `swift build`; the owner looks at it.
8. **Pipeline and docs.** `make-update-key.sh`, `make-release.sh`, README, How to open. Verify: `sh -n` on both scripts; `make-release.sh` with a temp key file and `DOWNLINK_BUILD_CACHE` (only if no Downlink is running) produces an `update.json` that slice 1's verifier accepts with the matching test key.
9. **Gate A (owner and coordinator, not the builder).**
   - Generate the real key, paste the public key, build 1.2.0 and install it in `/Applications`.
   - Build a local 1.2.1 (versions.env edited temporarily and reverted).
   - Open the app with `DOWNLINK_UPDATE_BASE=file://…/build.nosync/` and run the update.
   - Record: any App Management prompt, any Gatekeeper prompt, which privacy prompts return, downloads resuming, and the rollback banner (rehearse with a read-only parent).
   - If macOS blocks the swap outright, ship with the Open Disk Image path as the main route and revisit.
10. **code-review**, then publish 1.2.0.

## Builder constraints

- **Skills.** karpathy-guidelines; tdd; impeccable for the UI; code-review at the end.
- **Never launch the app.** `swift build` and `swift test` only.
- **Bundle and DMG builds** only if both `pgrep -f '/Applications/Downlink.app/Contents/MacOS/Downlink'` and `pgrep -f 'Downlink \(Debug\)\.app/Contents/MacOS/Downlink'` print nothing.
- **Off limits.** No sudo, no lldb, no global installs.
- **Location.** The repo stays in `~/Documents/Downlink.nosync`, which is iCloud-excluded on purpose.
- **The real signing key.** Tests generate their own keypairs and never touch the keychain. Generating the real key is a one-time owner-approved step: the script prints instructions and the coordinator runs it.
- **Tests.** No network, nothing under `/Applications`, no `/usr/bin/open`.
- **No new Swift dependencies.**

## Risks

- **App Management (macOS 13 and later) may block an ad-hoc app from replacing its own bundle,** or prompt for it. I could not test this, and Sparkle would hit the same thing. Mitigations: rollback, the plain-words banner, Open Disk Image, and Gate A before release.
- **Privacy prompts return after every update** until signing changes.
- **Key loss or theft.** See Trust model.
- **A release published without `update.json`** is invisible to the updater. `make-release.sh` prints the full command to prevent that.
- **Hidden backup after a crash mid-swap.** Power loss between the two renames leaves the app only in the hidden stage folder.
- **A different admin user owns the old bundle.** The swap works but the old copy may not delete; the sweep retries.
- **`Process` fd inheritance** is assumed closed by default. The launcher test proves it.
- **The `Privacy_AppBundles` settings deep link** is from memory; verify it or fall back to plain text.

## Out of scope

- Sparkle, delta updates, background or silent installs, install-on-quit, skip-this-version, beta channels.
- Thin arm64 updates; the updater always installs the universal DMG.
- Privileged installs for standard accounts.
- Developer ID or notarisation.
- Changing the torlink updater.
- CI.

## Owner decisions wanted

1. Approve built-in over Sparkle (D1).
2. Approve notes being fixed at build time (D2).
3. Later, after Gate A: whether to try a self-signed identity to keep privacy grants.

## Owner decisions (2026-11-30)

- Built-in updater over Sparkle (D1) and notes fixed at build time (D2): accepted as recommended by the coordinator on the owner's ask to figure out updates; the owner can overrule.
- Generating the real signing key into his login keychain is a separate yes/no asked before Gate A.
