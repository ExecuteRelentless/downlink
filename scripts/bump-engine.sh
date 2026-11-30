#!/bin/sh
# bump-engine.sh <torlnk-version> [node-version]
# Pins torlnk exactly in engine/package.json and regenerates engine/package-lock.json without
# running install scripts. With a node version, also refreshes NODE_VERSION and both darwin
# tarball hashes in engine/versions.env from nodejs.org's SHASUMS256.txt. Also pins
# TORLINK_COMMIT to the commit of tag v<torlnk-version> and stops if engine/patches no longer
# apply there (rebase them in the torlink-src checkout, then torlink-src.sh refresh).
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

# The tag's commit: a peeled annotated tag (^{}) wins over the tag object itself.
tags="$(git ls-remote "$TORLINK_REPO" "refs/tags/v$torlnk" "refs/tags/v$torlnk^{}")"
commit="$(echo "$tags" | awk '/\^\{\}$/ { print $1 }')"
[ -n "$commit" ] || commit="$(echo "$tags" | awk 'NR == 1 { print $1 }')"
[ -n "$commit" ] || { log "no tag v$torlnk in $TORLINK_REPO"; exit 1; }
sed -i '' -e "s/^TORLINK_COMMIT=.*/TORLINK_COMMIT=$commit/" "$mac/engine/versions.env"

sed -i '' -e "s/\"torlnk\": \"[^\"]*\"/\"torlnk\": \"$torlnk\"/" "$mac/engine/package.json"
grep -q "\"torlnk\": \"$torlnk\"" "$mac/engine/package.json" || { log "could not pin torlnk in package.json"; exit 1; }

host_dir="$(fetch_node "$(uname -m)")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cp "$mac/engine/package.json" "$work/"
(cd "$work" && npm_isolated "$host_dir" "$host_dir/lib/node_modules/npm/bin/npm-cli.js" install --package-lock-only --ignore-scripts >&2)
cp "$work/package-lock.json" "$mac/engine/package-lock.json"
"$mac/scripts/torlink-src.sh" checkout >/dev/null || {
  log "engine/patches no longer apply to torlink $torlnk ($commit): rebase them in"
  log "$cache/torlink-src/$commit, then run torlink-src.sh refresh"
  exit 1
}
log "torlnk $torlnk ($commit), node $NODE_VERSION, patches apply: commit engine/ and run make-engine.sh"
