#!/bin/bash
# Daily check of Downlink against the newest torlink release, run locally:
#   1. refreshes a private clone of the repo in ~/Library/Caches (launchd jobs
#      can't read ~/Documents without Full Disk Access, so it never uses your
#      working copy),
#   2. installs the newest torlnk release from npm into a temp prefix and runs
#      the app's tests against it, so a torlink change that breaks the app
#      shows up before anyone presses Update,
#   3. checks that engine/patches still apply to that release's tag, so a
#      rebase is known about before the next pin bump.
# A failure posts a macOS notification; everything is logged to
# ~/Library/Logs/Downlink/upstream-watch.log.
#
# usage: upstream-watch.sh <owner/repo>
set -uo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
REPO="${1:?usage: upstream-watch.sh <owner/repo>}"
WORK="$HOME/Library/Caches/Downlink/upstream-watch"
LOG_DIR="$HOME/Library/Logs/Downlink"
LOG="$LOG_DIR/upstream-watch.log"
mkdir -p "$LOG_DIR" "$WORK"
exec >>"$LOG" 2>&1

say() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
fail() {
  say "FAILED: $1"
  osascript -e "display notification \"$1 (see ~/Library/Logs/Downlink)\" with title \"Downlink torlink check\"" >/dev/null 2>&1 || true
  exit 1
}

say "---- start ($REPO)"
if [ -d "$WORK/repo/.git" ]; then
  git -C "$WORK/repo" fetch --quiet origin main && git -C "$WORK/repo" reset --quiet --hard origin/main || fail "could not refresh the watch clone"
else
  gh repo clone "$REPO" "$WORK/repo" -- --quiet || fail "could not clone $REPO"
fi
say "repo at $(git -C "$WORK/repo" log -1 --format='%h %s')"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
npm install --prefix "$TMP" --ignore-scripts --no-audit --no-fund --silent torlnk@latest || fail "could not install the latest torlnk"
LATEST="$("$TMP/node_modules/.bin/torlnk" --version 2>/dev/null | tail -1)"
say "testing against $LATEST"

cd "$WORK/repo" || fail "watch clone missing"
run_tests() { DOWNLINK_TEST_TORLNK="$TMP/node_modules/.bin/torlnk" swift test >"$TMP/test.log" 2>&1; }
# The suite has timing checks, so a busy Mac fails it; wait for the load to drop and try once more.
calm() {
  for _ in $(seq 1 30); do
    [ "$(sysctl -n vm.loadavg | awk '{ printf "%d", $2 }')" -lt "$(( $(sysctl -n hw.ncpu) * 2 ))" ] && return
    sleep 60
  done
}
run_tests || {
  say "first run failed (load $(sysctl -n vm.loadavg)): $(grep -E 'Test run with' "$TMP/test.log" | tail -1)"
  calm
  say "retrying (load $(sysctl -n vm.loadavg))"
  run_tests || {
    tail -30 "$TMP/test.log"
    fail "Downlink tests fail against $LATEST"
  }
}
say "tests pass against $LATEST: $(grep -E 'Test run with' "$TMP/test.log" | tail -1)"

# The bundled torlnk carries engine/patches; a release they no longer apply to needs a rebase.
TORLINK_REPO="$(sed -n 's/^TORLINK_REPO=//p' "$WORK/repo/engine/versions.env")"
# `torlnk --version` prints "torlink v1.11.1"; tags are v1.11.1.
VER="$(echo "$LATEST" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | tail -1)"
[ -n "$VER" ] || fail "could not read a version from '$LATEST'"
TAGS="$(git ls-remote "$TORLINK_REPO" "refs/tags/v$VER" "refs/tags/v$VER^{}")" || fail "could not list torlink's tags"
TAG_COMMIT="$(echo "$TAGS" | awk '/\^\{\}$/ { print $1 }')"
[ -n "$TAG_COMMIT" ] || TAG_COMMIT="$(echo "$TAGS" | awk 'NR == 1 { print $1 }')"
[ -n "$TAG_COMMIT" ] || fail "torlink has no tag v$VER"
git init -q "$TMP/src" && git -C "$TMP/src" fetch -q --depth 1 "$TORLINK_REPO" "$TAG_COMMIT" \
  && git -C "$TMP/src" -c advice.detachedHead=false checkout -q FETCH_HEAD || fail "could not fetch torlink v$VER"
for PATCH in "$WORK/repo"/engine/patches/*.patch; do
  [ -f "$PATCH" ] || continue
  git -C "$TMP/src" apply --check "$PATCH" || fail "$(basename "$PATCH") needs a rebase onto torlink v$VER"
done
say "engine/patches apply to torlink v$VER ($TAG_COMMIT)"
