#!/bin/bash
# Daily upstream watch for a fork of torlink, run locally (GitHub Actions stays
# off on the fork):
#   1. merges upstream main into the fork on GitHub (gh repo sync),
#   2. refreshes a private clone of the fork in ~/Library/Caches (launchd jobs
#      can't read ~/Documents without Full Disk Access, so it never uses your
#      working copy),
#   3. installs the newest torlnk release into a temp prefix and runs the Mac
#      app's tests against it, so an upstream change that breaks the app shows
#      up before you update.
# A failure posts a macOS notification; everything is logged to
# ~/Library/Logs/Torlink/upstream-watch.log.
#
# usage: upstream-watch.sh <fork owner/repo> [upstream owner/repo]
set -uo pipefail

export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
FORK="${1:?usage: upstream-watch.sh <fork owner/repo> [upstream owner/repo]}"
UPSTREAM="${2:-baairon/torlink}"
WORK="$HOME/Library/Caches/Torlink/upstream-watch"
LOG_DIR="$HOME/Library/Logs/Torlink"
LOG="$LOG_DIR/upstream-watch.log"
mkdir -p "$LOG_DIR" "$WORK"
exec >>"$LOG" 2>&1

say() { echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*"; }
fail() {
  say "FAILED: $1"
  osascript -e "display notification \"$1 (see ~/Library/Logs/Torlink)\" with title \"Torlink upstream watch\"" >/dev/null 2>&1 || true
  exit 1
}

say "---- start ($FORK <- $UPSTREAM)"
gh repo sync "$FORK" --source "$UPSTREAM" --branch main || fail "could not merge $UPSTREAM into $FORK (conflict?)"
say "synced $FORK with $UPSTREAM"

if [ -d "$WORK/repo/.git" ]; then
  git -C "$WORK/repo" fetch --quiet origin main && git -C "$WORK/repo" reset --quiet --hard origin/main || fail "could not refresh the watch clone"
else
  gh repo clone "$FORK" "$WORK/repo" -- --quiet || fail "could not clone $FORK"
fi
say "fork at $(git -C "$WORK/repo" log -1 --format='%h %s')"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
npm install --prefix "$TMP" --ignore-scripts --no-audit --no-fund --silent torlnk@latest || fail "could not install the latest torlnk"
LATEST="$("$TMP/node_modules/.bin/torlnk" --version 2>/dev/null | tail -1)"
say "testing against $LATEST"

cd "$WORK/repo/mac" || fail "mac/ folder missing in $FORK"
TORLINK_MAC_TEST_TORLNK="$TMP/node_modules/.bin/torlnk" swift test >"$TMP/test.log" 2>&1 || {
  tail -30 "$TMP/test.log"
  fail "Mac app tests fail against $LATEST"
}
say "tests pass against $LATEST: $(grep -E 'Test run with' "$TMP/test.log" | tail -1)"
