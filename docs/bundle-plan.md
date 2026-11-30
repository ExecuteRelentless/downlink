# Bundle plan: one self-contained, unsigned download

## Goal

Ship the Mac app as one DMG on GitHub Releases that runs on a clean macOS 15+ Mac with no Node, npm or Terminal. The app carries its own Node runtime and a pinned torlnk, updates torlnk itself from the Update button, and always falls back to the built-in copy. It is ad-hoc signed, not notarised, so the README owns the "Open Anyway" step.

## Findings

Measured on this Mac on 2026-11-28 unless marked as an estimate or unverified.

### torlnk payload (1.11.1)

- **Shape.** The npm tarball is 10 files, 193 KB, with no lockfile; the weight is its 209 dependency folders. Registry integrity: `sha512-aHqdoVtM6E4u2Okd0mYplpJ6eLvV8qutFIAVOIKb+rYRiFKl7CCeKlifugVNMaaAYLxXD/AgLt+Rat5A+0OSUw==`.
- **Payload is arch-independent.** `node-gyp-build` and `require-addon` pick `prebuilds/darwin-<arch>` at run time, so one payload serves both architectures.

| Module | Needed by | Darwin prebuilds in tarball | If missing |
|---|---|---|---|
| `utp-native` 2.5.3 | webtorrent (optional) | arm64 and x64 | `utp.cjs` catches the error; uTP off |
| `bufferutil` 4.2.0 | bittorrent-tracker / ws (optional) | arm64 and x64 | ws falls back to JS |
| `utf-8-validate` 6.1.0 | same | arm64 and x64 | not even resolved on this Node |
| `fs-native-extensions` 1.5.5 | random-access-file (optional) | arm64 and x64 | `try/catch`, null |
| `node-datachannel` 0.32.3 | webrtc-polyfill | none (664 KB of JS; the binary comes only from an install script) | stubbed, see below |
| `bare-fs`, `bare-url`, `bare-path`, `bare-buffer` | Bare runtime only | `.bare` files, unusable by Node | never loaded |

- **uTP stays on.** Both darwin prebuilds ship in the tarball, so `TORLINK_NO_UTP` is not needed.
- **`node-datachannel` is safe to delete.** I traced `cli.cjs --version` with a resolve hook: with `TORLINK_NO_WEBRTC=1`, neither `webrtc-polyfill` nor `node-datachannel` is resolved. Without the variable, `cli.cjs` catches the failed `require` and installs the same stub. Both paths need Node 22.15+ (`module.registerHooks`).
- **`--version` loads the whole module graph**, including `utp-native`, `bufferutil` and `fs-native-extensions`, so it is a real load test.
- **Signatures.** arm64 prebuilds are linker-signed ad-hoc; x64 prebuilds are unsigned, which Intel allows.
- **Licences.** 183 MIT, 19 Apache-2.0, 9 ISC, a few BSD, BlueOak and dual licences, and one MPL-2.0 (`node-datachannel`, which gets pruned). 14 packages ship no licence file.
- **Sizes.** A raw `--ignore-scripts` install is about 63 MB. Prunable: source maps 11.9 MB, type declarations and docs up to 13.9 MB (the plan prunes only the declarations), non-darwin prebuilds 8.5 MB, darwin `.bare` 1.1 MB, `node-datachannel` 1.3 MB. Estimated after pruning: 28–32 MB.

### Node

- **Lines today.** 22.23.5 (maintenance, ends April 2027), 24.22.3 "Krypton" (LTS), 26.13.1 "Lithium" (newest LTS). The v27 alpha no longer lists a darwin-x64 tarball; 24 and 26 still do.
- **v24.22.3 darwin-arm64.** `bin/node` is 116.9 MB; the bundled npm 11.19.1 is 12.2 MB; `LICENSE` is 158 KB. The `tar.xz` is 27.5 MB (arm64) and 29.3 MB (x64).
- **Pinned hashes (`tar.xz`).** arm64 `1d64136c8a43d648d1b3bad10797a4c995b1ca032d2bde8799de43b37f058fe5`; x64 `4daeec962855c1a6e66cda398a25037319dc1bbd4a0939188b3547afbbfb6490`.
- **Signature.** The nodejs.org build in `/usr/local/bin/node` (22.20.0) is signed `Developer ID Application: Node.js Foundation (HX7739G8FX)` with hardened runtime and the `allow-jit`, `allow-unsigned-executable-memory` and `disable-library-validation` entitlements. It links only system libraries. I did not inspect the v24 tarball binary's signature; the build asserts it.
- **Stripping** would save 20 MB per slice at most and would break that signature. Not worth it.
- **Rosetta is installed here**, so the x64 slice can be smoke-tested with `arch -x86_64`.

### Repo and machine

- `mac/build/` already holds iCloud conflict copies (`Downlink 3.app`, `Downlink (Debug) 3.app`), so `~/Documents` is syncing build output.
- The root `.gitignore` ignores `package-lock.json`; `mac/.gitignore` must re-include the engine lockfile.
- The current release app binary is 4.3 MB thin.

### Quarantine and Gatekeeper (reasoned, not tested here)

- **A browser-downloaded DMG is quarantined**, and the app copied out of it inherits the attribute.
- **First launch is blocked.** An ad-hoc signature fails assessment, and macOS 15 removed the Control-click bypass. The path is System Settings > Privacy & Security > Open Anyway, then authentication.
- **A fully unsigned arm64 binary, or a broken seal, reads "is damaged" instead**, which has no Open Anyway. The seal must verify strictly.
- **Nested `node` exec.** Keeping node's Developer ID signature means it should pass an exec check on its own merits, as well as being inside the approved bundle. Unsigned apps with sidecar binaries (Tauri, qBittorrent builds) work this way. Owner verifies in slice 8.
- **Updater downloads are not quarantined.** The app is unsandboxed and must not set `LSFileQuarantineEnabled`, so files written by its npm child carry no quarantine attribute.
- **JIT.** The app is ad-hoc signed without hardened runtime, so it needs no entitlements. Node keeps its own hardened runtime with `allow-jit`.
- **Firewall.** With the macOS firewall on, Developer-ID-signed software is allowed by default, so a node that keeps its signature should not raise an "accept incoming connections" prompt. An ad-hoc node would, after every app update.

## Decisions

### B1. Node 24 LTS, pinned 24.22.3, universal

- **Line.** Node 24 outlives 22, still ships x64, and has `registerHooks`. Node 26 is newer than anything torlnk has been run on here (this Mac runs 23.9).
- **Universal, one DMG.** `lipo` the two official slices. Per-arch DMGs break "one download" and make a non-technical user pick a chip. Cost: about 120 MB more on disk and 28 MB more to download.
- **Thin escape hatch.** `ARCHS=arm64` on the release script builds a thin DMG. Revisit dropping Intel when Node drops x64.
- **Keep node's Developer ID signature.** No strip, no re-sign. Fallback if `codesign --verify --strict` fails on the lipo'd file or on sealing the app: `codesign --force --sign -` on node, and record the firewall-prompt cost.
- **Ship only `bin/node`, `LICENSE`, and `lib/node_modules/npm`** minus `docs/` and `man/`. No headers, corepack or npx.

### B2. torlnk payload pinned by lockfile

- **Inputs committed in `mac/engine/`.** `package.json` (exact `torlnk`), `package-lock.json`, and `versions.env` (app version, Node version, both sha256 values).
- **Install.** `npm ci --ignore-scripts --omit=dev --no-audit --no-fund` in a staging copy, using the downloaded node and its npm, never Homebrew's.
- **Prune (pattern rules only).**
  - `node_modules/node-datachannel`
  - `node_modules/torlnk/preview`
  - every `.bin`
  - `prebuilds/*` other than `darwin-arm64` and `darwin-x64`
  - `*.bare`
  - `*.map`
  - `*.d.ts`, `*.d.mts`, `*.d.cts`
- **No pruning by folder name.** `test`, `docs` and `examples` folders stay, because some packages load from them.
- **Notices before pruning.** `THIRD_PARTY_NOTICES.txt` covers every package in the payload and in npm's tree: name, version, licence id, licence text. A licence id outside the allowlist fails the build. A package with no licence file gets its id plus a warning line.
- **Build assertion.** The pinned torlnk must be at or above `ToolLocator.minimumTorlnk`.

### B3. App-owned updater using bundled npm

- **Why npm.** Resolving and fetching 200 tarballs ourselves is a package manager. npm verifies sha512 integrity and costs about 10 MB.
- **Rejected alternative.** Publishing pre-built engine archives on our own Releases gives a tested payload but needs the owner to act for every torlnk release.
- **Install target.** `~/Library/Application Support/<bundle-id>/engine-updates/<version>/`, with an explicit version, never `@latest`.
- **Isolation.** Pass `--userconfig /dev/null --globalconfig /dev/null --registry https://registry.npmjs.org/ --cache <Caches>/<bundle-id>/npm`, with a minimal environment.
- **Updates are not pruned** (about 63 MB each).
- **The system-torlnk override is dropped.** That removes `Settings.torlnkOverride`, `useTorlnk(at:)`, "Locate Manually…", PATH and login-shell discovery, and the Nix and `sudo` outcomes. One code path is what "never break the user" needs.
- **Developer override stays, environment only.** `DOWNLINK_ENGINE` and `DOWNLINK_NODE` for `swift run` and tests; `DOWNLINK_TEST_TORLNK` keeps working for `upstream-watch.sh`.

### B4. Always run `node <cli.cjs> …`

- No shebang, no PATH lookup. `EngineConfig` and `SearchRunner` gain a `node` URL.
- Child `PATH` becomes `<node dir>:/usr/bin:/bin`.
- The version probe uses the same child environment (it currently omits `TORLINK_NO_WEBRTC`).
- The orphan sweep still matches, because the command line contains `cli.cjs` and `serve`.

### B5. Output and caches off iCloud

- Bundles and DMGs go to `mac/build.nosync/`.
- Downloads and staging go to `${DOWNLINK_BUILD_CACHE:-~/Library/Caches/Downlink/build}`.
- Run `xattr -cr` on the bundle before signing.

## Bundle layout

```
<App>.app/Contents/
  Info.plist                    no LSFileQuarantineEnabled
  MacOS/Downlink                 universal app binary
  Helpers/node                  universal, nodejs.org signature intact
  Resources/
    AppIcon.icns
    engine/
      engine.json               {"torlnk":"1.11.1","node":"24.22.3","npm":"11.19.1","archs":[…]}
      package.json, package-lock.json
      node_modules/torlnk/dist/cli.cjs, node_modules/…
    npm/                        bin/npm-cli.js, lib, node_modules
    licenses/NODE-LICENSE.txt, THIRD_PARTY_NOTICES.txt
```

| Part | Installed (estimate) |
|---|---|
| node, universal | ~237 MB |
| engine payload | ~30 MB |
| npm | ~10 MB |
| app binary and icon | ~9 MB |

Targets: universal at most 300 MB installed and 75 MB as a DMG; thin arm64 about 165 MB and 40 MB.

## Update flow

### On-disk state

```
engine-updates/
  1.12.0/            verified install: package.json, package-lock.json, node_modules/, engine.json
  1.11.5/            one previous
  rejected.json      {"1.13.0":"serve did not become healthy"}
  .staging-<uuid>/   in flight; swept at launch
```

### Selection at launch (`EngineResolver`, pure, no process spawned)

1. Drop and delete updates that are at or below the bundled version, below the minimum, or rejected.
2. Order: newest update, one previous update, then bundled. Delete anything older.
3. An empty order means the damaged-bundle screen.

### Start and fallback

1. Run the chosen engine's `--version`, then the existing `EngineProcess.start()` health wait.
2. If an updated engine fails to start, or exits within 10 s of its first start, try the next in the order.
3. Persist the rejection only if the fallback then starts healthy; otherwise the fault is not the version, and the existing failed screen shows.
4. Before a version's first real start, copy `engine/data/*.json` to `engine-backups/<previous version>/`. Restore it only if the fallback engine fails on the newer state.
5. Banner after a fallback: "torlink 1.12.0 didn't start, so the app is using 1.11.1."

### Install (`UpdateInstaller`, from the Update button only)

1. Check free space (300 MB) and create the staging folder.
2. Run npm install with a 300 s timeout, cancellable.
3. Confirm the installed `package.json` version.
4. Self-test: `--version` prints the version, then `serve` reaches `/health` in a temp state dir and stops. No network; the torrent client is lazy.
5. Write `engine.json`, rename into place, delete the npm cache.
6. Re-resolve and restart the engine through the existing start chain.

### Outcomes and gates

- **Outcomes.** `.installed`, `.failed(tail)` (nothing changed; Try Again), `.rejected(reason)` (version recorded and not offered again), `.needsNewerApp`.
- **Node gate.** Read `engines.node` from the registry document already fetched. A `>=N` above the bundled Node gives `.needsNewerApp` with a link to Releases. An unparseable range proceeds to the self-test.
- **Minimum and major gates.** The minimum-version gate applies to every candidate. A newer major still installs after the self-test; the popover says it is untested, and the existing banner stays.
- **Offline.** Launch never needs the network. The daily check fails silently. An offline install is a plain failure.
- **Settings.** A new "Engine" section shows "torlink 1.12.0 (updated) · Node 24.22.3", with Check Now, Revert to Built-In (only when updated), and Acknowledgements.

## Gatekeeper and first-run UX

- **Signing order.**
  1. `codesign --force --sign -` on every `.node` under `Resources/engine`.
  2. Leave `Helpers/node` untouched.
  3. `codesign --force --sign - --timestamp=none` on the app, with no `--deep` and no `--options runtime`.
- **Expected verification.** `codesign --verify --deep --strict` reports valid. `codesign -dv Helpers/node` shows `TeamIdentifier=HX7739G8FX`. `spctl -a -t exec` rejects the app; that is expected.
- **What the user sees (macOS 15, best-known wording; owner confirms on a real download).**
  1. First open: "“<App>” Not Opened. Apple could not verify “<App>” is free of malware that may harm your Mac or compromise your privacy." Buttons: Done, Move to Trash.
  2. System Settings > Privacy & Security > Security: "“<App>” was blocked to protect your Mac." Button: Open Anyway (offered for about an hour).
  3. Confirmation: "Open “<App>”?" Button: Open Anyway. Then password or Touch ID.
- **Each new app download repeats this**, and macOS re-asks for Downloads and local-network access. Engine updates do not.
- **Translocation.** `InstallLocation.classify(bundlePath:volumeReadOnly:)` returns `.translocated` (path contains `/AppTranslocation/`), `.diskImage` (read-only volume under `/Volumes/`), or `.fine`.
- **The move alert.** For the first two, an alert shows before the engine starts: "Move <App> to your Applications folder", with Quit (default) and Continue Anyway. The app never writes into its bundle, so Continue works. There is no self-move code.
- **Contingency.** Only if the owner check shows nested `node` blocked: have the app remove quarantine from its own bundle when not translocated.

## Build and release pipeline

- **`scripts/verify-sha256.sh <file> <hex>`** exits non-zero on mismatch.
- **`scripts/make-engine.sh`**
  1. Download both node tarballs into the cache, verify against `versions.env`, and delete on mismatch.
  2. Extract node, npm and `LICENSE`; `lipo -create` the two slices.
  3. Run `npm ci` in staging.
  4. Run `bundletool notices`, `bundletool prune`, `bundletool manifest`.
  5. Publish as `<cache>/engine/current`, keyed by the hash of the lockfile and `versions.env`.
- **`scripts/build-app.sh [debug|release]`** gains the engine copy with `cp -cR` (APFS clone), the signing order above, and `build.nosync/` output. Debug uses host-arch node; release builds with `--arch arm64 --arch x86_64`.
- **`scripts/make-release.sh`**
  1. Refuse to run if the `pgrep` in the builder constraints prints anything.
  2. Build the release bundle and verify it.
  3. Run `Helpers/node …/cli.cjs --version` natively and under `arch -x86_64`.
  4. Stage the app, an `Applications` symlink, and `How to open.txt`.
  5. `hdiutil create -fs HFS+ -format ULMO`, then `hdiutil verify`.
  6. Write the `.sha256`, then print (not run) `gh release create v<version> <dmg> <dmg>.sha256 --repo ExecuteRelentless/downlink`.
- **`scripts/bump-engine.sh <torlnk> [node]`** regenerates the lockfile with `--package-lock-only --ignore-scripts` and refreshes hashes from `SHASUMS256.txt`.
- **`mac/.gitignore`** adds `build.nosync/` and `!engine/package-lock.json`.
- **Reproducibility.** Inputs are fully pinned (node sha256, npm lockfile integrity). Outputs are not bit-identical, because of `hdiutil` and signing metadata. The release notes carry the DMG sha256.
- **`upstream-watch.sh`** keeps working through `DOWNLINK_TEST_TORLNK`.

## README changes

- **Install.** Download the DMG, drag to Applications, open, then the three Open Anyway steps with the wording above.
  - Terminal alternative: `xattr -dr com.apple.quarantine /Applications/<App>.app`.
  - "Is damaged" means download again.
- **What's inside.** Node 24 from nodejs.org, torlnk from npm, npm itself, and where the licences are.
- **Updating torlink.** Replace the global-npm section with the app-owned flow, the automatic fallback, Revert to Built-In, and the fact that app updates repeat Open Anyway.
- **Where things live.** Add `engine-updates/` and `engine-backups/`.
- **Build.** The three scripts, the cache location, `build.nosync`.
- **Testing.** Engine tests use the staged payload.
- Remove the Node and `npm i -g` prerequisites.

## Seams

| Seam | Catches | Misses |
|---|---|---|
| `EngineResolver`, pure | ordering, stale updates after an app upgrade, rejected and minimum gates, keep-one pruning, empty order | whether an engine actually runs |
| `EngineStore` on temp dirs | scanning, staging sweep, atomic promote, `rejected.json` round trip, half-written installs ignored | disk-full behaviour |
| `UpdateInstaller` with a fake node/npm script and an injected self-test | exact npm arguments and isolation flags, version mismatch, failure tail, self-test failure records a rejection, nothing promoted on failure | real registry and npm behaviour |
| Fallback policy in `AppModel` with a fake engine starter | rejection persists only when the fallback is healthy; bundled failure shows the failed state | timing of a real crash |
| Node range gate, pure | `>=22`, `>=26`, odd ranges pass through | full semver ranges |
| `InstallLocation`, pure on paths | translocated, disk image, Applications, a dev build folder | future translocation path changes |
| `BundleKit` notices, prune, manifest on a fixture `node_modules` | scoped and nested packages, licence field shapes, missing licence file, unknown id fails, prune keeps darwin prebuilds and licence files | a package that needs a pruned file at run time |
| `verify-sha256.sh` run from a test on temp files | mismatch exits non-zero, match passes | the download itself |
| Bundled-engine smoke suite on the staged payload (skips if not built) | `--version`, `serve` health with `node-datachannel` absent, uTP prebuild loads, both slices where Rosetta exists | transfers, real Intel hardware |

No UI tests. No network in the default suite.

## Vertical slices

1. **Run through node.**
   - Build: B4, `Tools` carrying node and cli, the env override.
   - Red: engine and search tests run with an explicit node.
   - Verify: `swift test`; `pgrep -fl "cli.cjs serve"` prints nothing.
2. **BundleKit and bundletool.**
   - Build: notices, prune, manifest, and the sha256 script.
   - Red: fixture tests.
   - Verify: `swift test`.
3. **`make-engine.sh`.**
   - Build: `mac/engine/` inputs and the staged payload.
   - Red: the smoke suite.
   - Verify: `lipo -archs`; `codesign -dv` on node; `du -sh` against the size targets.
4. **Bundled-first resolution.**
   - Build: `EngineResolver`, `EngineStore`, the damaged-bundle `SetupView`; delete PATH discovery and the override.
   - Red: resolver and store tests.
   - Verify: `swift test`.
5. **Bundle assembly.**
   - Build: `build-app.sh` changes.
   - Verify: `codesign --verify --deep --strict`; the bundle's `Helpers/node … --version`. Do not launch.
6. **Updater.**
   - Build: `UpdateInstaller`, the fallback policy, the Node gate; delete `DownlinkUpdater`.
   - Red: installer and fallback tests.
   - Verify: `swift test`.
7. **Update and Engine UI (impeccable).**
   - Build: popover phases, the Settings section, the banner, `InstallLocation` and the move alert.
   - Red: `InstallLocation` tests.
   - Verify: `swift build`.
8. **Release.**
   - Build: `make-release.sh`, the README, `How to open.txt`.
   - Verify: `hdiutil verify`, the sha256 file.
   - Owner check on a browser-downloaded DMG: the Open Anyway wording, a search and a download (nested node runs), the firewall prompt, an engine update, idle CPU at 0 in Activity Monitor.
9. **Code review**, then fixes.

## Builder constraints

- **Skills.** karpathy-guidelines; tdd; impeccable for the setup and update UI; code-review at the end.
- **Never launch the app.** Use `swift build` and `swift test`.
- **Bundle and DMG builds** run only if `pgrep -f 'Downlink \(Debug\)\.app/Contents/MacOS/Downlink'` prints nothing.
- **Network.** The build scripts may download node from nodejs.org and torlnk from the npm registry, pinned and verified. Tests must not.
- **Off limits.** No lldb, no sudo, no global installs, no changes to `/opt/homebrew`, nothing outside `mac/`.
- **Names may shift.** The drives work is still landing in `mac/Sources`, and the rename pass owns "Downlink".

## Risks

- **Lipo'd node signature or sealing fails.** Fall back to ad-hoc node (B1).
- **Nested `node` blocked under quarantine.** Use the contingency above.
- **Dialog wording differs by macOS version.** Owner confirms before the README ships.
- **Intel is tested only under Rosetta.**
- **Node security fixes need an app release.**
- **Updates resolve dependency ranges fresh,** so users can get dependency versions nobody tested. The self-test and fallback are the guard.
- **A newer torlnk may rewrite state files** in a way the older one cannot read. The backup covers that.
- **Size.** About 290 MB installed.
- **A future torlnk may need a file the prune removes.** This affects only the bundled copy and is caught by the smoke suite at build time.
- **Licence completeness** for the 14 packages with no licence file.

## Out of scope

- Developer ID signing and notarisation.
- Auto-update of the app itself: now built in, see [self-update-plan.md](self-update-plan.md).
- Self-move to Applications.
- DMG background art.
- Windows or Linux builds.
- WebRTC peers.
- CI.
- Delta or pre-built engine archives.
- Homebrew cask.

## Owner decisions (2026-11-28)

- Bundle everything, ship UNSIGNED ("yes unsigned and bundle it"). No Developer ID, no notarisation.
- Universal (arm64 + x86_64) DMG, as recommended above.
