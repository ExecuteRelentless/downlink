#!/bin/sh
# Stage the bundled engine in the build cache, laid out like the app's Contents/:
#   Helpers/node                       nodejs.org binary, lipo'd when more than one arch
#   Resources/engine/                  package.json, package-lock.json, node_modules, engine.json
#   Resources/npm/                     npm from the same node release, minus docs and man
#   Resources/licenses/                NODE-LICENSE.txt, THIRD_PARTY_NOTICES.txt, TORLINK-PATCHES.txt
#                                      and the patch files
# ARCHS="arm64 x86_64" (default) or a single arch. Prints the staged folder; the newest is
# also <cache>/engine/current. Reuses a finished stage with the same inputs.
set -eu
. "$(dirname "$0")/engine-lib.sh"

archs="${ARCHS:-arm64 x86_64}"
key="$( { cat "$mac/engine/versions.env" "$mac/engine/package.json" "$mac/engine/package-lock.json" \
          "$mac/scripts/make-engine.sh" "$mac/scripts/engine-lib.sh" "$mac/scripts/torlink-src.sh" \
          "$mac"/engine/patches/*.patch "$mac"/Sources/BundleKit/*.swift \
          "$mac/Sources/bundletool/main.swift" "$mac/Sources/DownlinkKit/EngineManifest.swift" \
          "$mac/Sources/DownlinkKit/EngineResolver.swift"; echo "$archs"; } \
        | /usr/bin/shasum -a 256 | cut -c1-16)"
out="$cache/engine/$key"
mkdir -p "$cache/engine"
if [ -f "$out/.complete" ]; then
  ln -sfn "$key" "$cache/engine/current"
  echo "$out"
  exit 0
fi

host_dir="$(fetch_node "$(uname -m)")"

stage="$cache/engine/.stage-$key"
rm -rf "$stage"
mkdir -p "$stage/Helpers" "$stage/Resources/engine" "$stage/Resources/licenses"

# 1. node, untouched apart from lipo: each slice keeps its nodejs.org signature. The
# positional list keeps cache paths with spaces in one piece.
set --
for arch in $archs; do
  dir="$(fetch_node "$arch")"
  set -- "$@" "$dir/bin/node"
done
if [ $# -eq 1 ]; then cp "$1" "$stage/Helpers/node"; else /usr/bin/lipo -create "$@" -output "$stage/Helpers/node"; fi
# Fallback (bundle plan B1): a lipo'd node that no longer verifies is signed ad-hoc, at the
# cost of a firewall prompt after every app update.
if ! codesign --verify --strict "$stage/Helpers/node" 2>/dev/null; then
  log "WARNING: lipo'd node fails strict verification; signing it ad-hoc"
  codesign --force --sign - --timestamp=none "$stage/Helpers/node"
fi
cp "$host_dir/LICENSE" "$stage/Resources/licenses/NODE-LICENSE.txt"
cp -R "$host_dir/lib/node_modules/npm" "$stage/Resources/npm"
rm -rf "$stage/Resources/npm/docs" "$stage/Resources/npm/man"

# 2. the torlnk payload, exactly as the lockfile pins it; no install scripts run.
cp "$mac/engine/package.json" "$mac/engine/package-lock.json" "$stage/Resources/engine/"
log "npm ci"
(cd "$stage/Resources/engine" && npm_isolated "$host_dir" "$stage/Resources/npm/bin/npm-cli.js" ci --ignore-scripts --omit=dev >&2)

# 2b. torlnk's own code, rebuilt from the pinned commit with engine/patches applied (typechecked,
# then tsup and postbuild), replaces the npm dist/. The runtime dependencies stay the lockfile's.
src="$("$mac/scripts/torlink-src.sh" build)"
for f in index.js cli.cjs webrtc-stub.mjs; do
  cp "$src/dist/$f" "$stage/Resources/engine/node_modules/torlnk/dist/$f"
done
log "torlnk dist built from $TORLINK_COMMIT with $(ls "$mac"/engine/patches/*.patch | wc -l | tr -d ' ') patch(es)"
{
  echo "torlnk in this app is torlink $(sed -n 's/.*"torlnk": "\([^"]*\)".*/\1/p' "$mac/engine/package.json")"
  echo "($TORLINK_REPO, commit $TORLINK_COMMIT), modified by Downlink."
  echo "It is built from that commit's source with these patches applied, which ship beside this file:"
  echo
  for p in "$mac"/engine/patches/*.patch; do echo "  $(basename "$p")"; done
  echo
  echo "torlink is MIT-licensed; its licence is in THIRD_PARTY_NOTICES.txt."
} > "$stage/Resources/licenses/TORLINK-PATCHES.txt"
cp "$mac"/engine/patches/*.patch "$stage/Resources/licenses/"

# 3. prune first so the notices list exactly what ships (prune never removes licence files).
swift build --package-path "$mac" --product bundletool >&2
bundletool="$(swift build --package-path "$mac" --show-bin-path)/bundletool"
"$bundletool" prune "$stage/Resources/engine" >&2
"$bundletool" notices "$stage/Resources/licenses/THIRD_PARTY_NOTICES.txt" \
  "$stage/Resources/engine/node_modules" "$stage/Resources/npm" >&2
"$bundletool" manifest "$stage/Resources/engine" "$NODE_VERSION" "$stage/Resources/npm" "$(echo $archs | tr ' ' ,)" "$ENGINE_FEATURES" >&2

touch "$stage/.complete"
rm -rf "$out"
mv "$stage" "$out"
ln -sfn "$key" "$cache/engine/current"
echo "$out"
