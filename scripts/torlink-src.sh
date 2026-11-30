#!/bin/sh
# torlink-src.sh checkout|test|build|refresh
# The torlink source the bundled engine is built from: TORLINK_COMMIT from engine/versions.env,
# with engine/patches/*.patch applied, in <cache>/torlink-src/<commit>.
#   checkout  fetch the pinned commit (once), reset to it, check its version against the torlnk
#             pin in engine/package.json, apply the patches with git am; prints the folder
#   test      checkout, then npm ci --ignore-scripts with torlink's lockfile, typecheck, vitest
#   build     checkout, npm ci, typecheck, then tsup and postbuild; prints the folder (dist/ inside)
#   refresh   rewrite engine/patches from the commits on top of the pin in that folder (after
#             working there: commit, then refresh)
set -eu
cmd="${1:?usage: torlink-src.sh checkout|test|build|refresh}"
. "$(dirname "$0")/engine-lib.sh"

src="$cache/torlink-src/$TORLINK_COMMIT"
# The patch commits carry their own author; git am also needs a committer, which stays local
# to this clone so the machine's identity is never used.
author_name="ExecuteRelentless"
author_email="202813250+ExecuteRelentless@users.noreply.github.com"

checkout() {
  mkdir -p "$src"
  if [ ! -d "$src/.git" ]; then
    git -C "$src" init -q
    git -C "$src" remote add origin "$TORLINK_REPO"
  fi
  git -C "$src" config user.name "$author_name"
  git -C "$src" config user.email "$author_email"
  git -C "$src" config commit.gpgsign false
  git -C "$src" am --abort >/dev/null 2>&1 || true
  if ! git -C "$src" cat-file -e "$TORLINK_COMMIT^{commit}" 2>/dev/null; then
    log "fetching torlink $TORLINK_COMMIT"
    git -C "$src" fetch -q --depth 1 origin "$TORLINK_COMMIT"
  fi
  git -C "$src" -c advice.detachedHead=false checkout -q --force --detach "$TORLINK_COMMIT"
  git -C "$src" clean -fdxq -e node_modules
  [ "$(git -C "$src" rev-parse HEAD)" = "$TORLINK_COMMIT" ] || { log "checkout is not $TORLINK_COMMIT"; exit 1; }
  pin="$(sed -n 's/.*"torlnk": "\([^"]*\)".*/\1/p' "$mac/engine/package.json")"
  have="$(sed -n 's/^  "version": "\([^"]*\)".*/\1/p' "$src/package.json")"
  [ "$have" = "$pin" ] || { log "torlink $TORLINK_COMMIT is $have, engine/package.json pins $pin"; exit 1; }
  for patch in "$mac"/engine/patches/*.patch; do
    [ -f "$patch" ] || continue
    git -C "$src" am -q --committer-date-is-author-date "$patch" || {
      git -C "$src" am --abort || true
      log "$(basename "$patch") no longer applies to $TORLINK_COMMIT"
      exit 1
    }
  done
}

# install <host-node-dir>: torlink's own dev dependencies, from its lockfile, no scripts.
install() {
  (cd "$src" && npm_isolated "$1" "$1/lib/node_modules/npm/bin/npm-cli.js" ci --ignore-scripts >&2)
}

run_node() { (cd "$src" && PATH="$host_dir/bin:/usr/bin:/bin" "$host_dir/bin/node" "$@"); }

case "$cmd" in
  checkout)
    checkout
    echo "$src"
    ;;
  test)
    checkout
    host_dir="$(fetch_node "$(uname -m)")"
    install "$host_dir"
    run_node node_modules/typescript/bin/tsc --noEmit >&2
    run_node node_modules/vitest/vitest.mjs run >&2
    ;;
  build)
    checkout
    host_dir="$(fetch_node "$(uname -m)")"
    install "$host_dir"
    run_node node_modules/typescript/bin/tsc --noEmit >&2
    run_node node_modules/tsup/dist/cli-default.js >&2
    run_node scripts/postbuild.cjs >&2
    echo "$src"
    ;;
  refresh)
    [ -d "$src/.git" ] || { log "no checkout at $src"; exit 1; }
    rm -f "$mac"/engine/patches/*.patch
    mkdir -p "$mac/engine/patches"
    git -C "$src" format-patch -q --zero-commit --no-signature -o "$mac/engine/patches" "$TORLINK_COMMIT"
    ls "$mac"/engine/patches/*.patch
    ;;
  *)
    log "usage: torlink-src.sh checkout|test|build|refresh"
    exit 1
    ;;
esac
