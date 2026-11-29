#!/bin/sh
# bump-engine.sh <torlnk-version> [node-version]
# Pins torlnk exactly in engine/package.json and regenerates engine/package-lock.json without
# running install scripts. With a node version, also refreshes NODE_VERSION and both darwin
# tarball hashes in engine/versions.env from nodejs.org's SHASUMS256.txt.
set -eu
torlnk="${1:?usage: bump-engine.sh <torlnk-version> [node-version]}"
node="${2:-}"
. "$(dirname "$0")/engine-lib.sh"

if [ -n "$node" ]; then
  sums="$(/usr/bin/curl -fsSL "https://nodejs.org/dist/v$node/SHASUMS256.txt")"
  arm="$(echo "$sums" | awk -v f="node-v$node-darwin-arm64.tar.xz" '$2 == f { print $1 }')"
  x64="$(echo "$sums" | awk -v f="node-v$node-darwin-x64.tar.xz" '$2 == f { print $1 }')"
  [ -n "$arm" ] && [ -n "$x64" ] || { log "node $node has no darwin tarballs"; exit 1; }
  sed -i '' -e "s/^NODE_VERSION=.*/NODE_VERSION=$node/" -e "s/^NODE_SHA256_ARM64=.*/NODE_SHA256_ARM64=$arm/" \
    -e "s/^NODE_SHA256_X64=.*/NODE_SHA256_X64=$x64/" "$mac/engine/versions.env"
  . "$mac/engine/versions.env"
fi

sed -i '' -e "s/\"torlnk\": \"[^\"]*\"/\"torlnk\": \"$torlnk\"/" "$mac/engine/package.json"
grep -q "\"torlnk\": \"$torlnk\"" "$mac/engine/package.json" || { log "could not pin torlnk in package.json"; exit 1; }

host_dir="$(fetch_node "$(uname -m)")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$mac/engine/package.json" "$work/"
(cd "$work" && npm_isolated "$host_dir" "$host_dir/lib/node_modules/npm/bin/npm-cli.js" install --package-lock-only --ignore-scripts >&2)
cp "$work/package-lock.json" "$mac/engine/package-lock.json"
log "torlnk $torlnk, node $NODE_VERSION: commit engine/ and run make-engine.sh"
