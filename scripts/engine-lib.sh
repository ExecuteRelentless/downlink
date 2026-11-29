# Shared by make-engine.sh and bump-engine.sh (sourced, POSIX sh).
mac="$(cd "$(dirname "$0")/.." && pwd)"
cache="${DOWNLINK_BUILD_CACHE:-$HOME/Library/Caches/Downlink/build}"
registry="https://registry.npmjs.org/"
. "$mac/engine/versions.env"

log() { echo "$(basename "$0"): $*" >&2; }

node_slice() { case "$1" in arm64) echo darwin-arm64 ;; x86_64) echo darwin-x64 ;; *) log "unknown arch $1"; return 1 ;; esac; }
node_sha() { case "$1" in arm64) echo "$NODE_SHA256_ARM64" ;; x86_64) echo "$NODE_SHA256_X64" ;; esac; }

# fetch_node <arch>: download (once) and verify the nodejs.org tarball, extract it (once),
# print the extracted folder. A tarball that fails verification is deleted.
fetch_node() {
  slice="$(node_slice "$1")" || return 1
  name="node-v$NODE_VERSION-$slice"
  tarball="$cache/downloads/$name.tar.xz"
  mkdir -p "$cache/downloads" "$cache/node"
  if [ ! -f "$tarball" ]; then
    log "downloading $name"
    /usr/bin/curl -fsSL --retry 3 -o "$tarball.part" "https://nodejs.org/dist/v$NODE_VERSION/$name.tar.xz" || return 1
    mv "$tarball.part" "$tarball"
  fi
  if ! "$mac/scripts/verify-sha256.sh" "$tarball" "$(node_sha "$1")"; then
    rm -f "$tarball"
    return 1
  fi
  dir="$cache/node/$name"
  if [ ! -x "$dir/bin/node" ]; then
    rm -rf "$dir.part" && mkdir -p "$dir.part"
    /usr/bin/tar -xJf "$tarball" -C "$dir.part" --strip-components 1 || return 1
    mv "$dir.part" "$dir"
  fi
  echo "$dir"
}

# npm_isolated <node-dir> <npm-cli.js> <args…>: npm with no user or global config (npm refuses
# /dev/null twice, so the global one is a path that never exists).
npm_isolated() {
  node_dir="$1"; npm_cli="$2"; shift 2
  PATH="$node_dir/bin:/usr/bin:/bin" "$node_dir/bin/node" "$npm_cli" "$@" \
    --userconfig /dev/null --globalconfig "$cache/none/npmrc" --registry "$registry" \
    --cache "$cache/npm-cache" --no-audit --no-fund --no-update-notifier
}
