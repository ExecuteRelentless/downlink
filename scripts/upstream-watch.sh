#!/bin/bash
# Daily check of Downlink against the newest torlink release, run locally:
#   1. refreshes a private clone of the repo in ~/Library/Caches (launchd jobs
#      can't read ~/Documents without Full Disk Access, so it never uses your
#      working copy),
#   2. installs the newest torlnk release from npm into a temp prefix and runs
#      the app's tests against it, so a torlink change that breaks the app
#      shows up before anyone presses Update,
#   3. checks that engine/patches still apply to that release's tag, so a
#      rebase is known about before the next pin bump,
#   4. when that release is newer than the pin, prepares the engine the next
#      Downlink release would ship (bump-engine, torlink's tests with the
#      patch, make-engine, the app's tests) in the clone and its own build
#      cache. Nothing is committed; the next run's reset drops the bump.
# A failure posts a macOS notification, and so does a new torlink that is
# ready for a release or needs a rebase (once per version, outcome and repo
# commit); everything is logged to ~/Library/Logs/Downlink/upstream-watch.log.
#
# usage: upstream-watch.sh <owner/repo>
set -uo pipefail

# UPSTREAM_WATCH_BIN puts stub tools first, for UpstreamWatchTests.
export PATH="${UPSTREAM_WATCH_BIN:+$UPSTREAM_WATCH_BIN:}/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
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
# notice <outcome> <text> <exit status>: a result about torlink $VER, posted once.
notice() {
  local key rc
  key="$VER $1 $(git -C "$WORK/repo" rev-parse --short HEAD)"
  say "$2"
  if [ "$(cat "$WORK/last-notice" 2>/dev/null)" = "$key" ]; then
    say "(notified already)"
  else
    osascript -e "display notification \"$2\" with title \"Downlink torlink check\"" >/dev/null 2>&1 || true
    echo "$key" >"$WORK/last-notice"
  fi
  rc="$3"
  [ "$rc" -eq 0 ] && rc="${YTDLP_STATUS:-0}"
  exit "$rc"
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
# run_tests [VAR=value...]: the app's tests with those variables set.
run_tests() { env "$@" swift test >"$TMP/test.log" 2>&1; }
# The suite has timing checks, so a busy Mac fails it; wait for the load to drop and try once more.
calm() {
  for _ in $(seq 1 30); do
    [ "$(sysctl -n vm.loadavg | awk '{ printf "%d", $2 }')" -lt "$(( $(sysctl -n hw.ncpu) * 2 ))" ] && return
    sleep 60
  done
}
tests_pass() {
  run_tests "$@" && return
  say "first run failed (load $(sysctl -n vm.loadavg)): $(grep -E 'Test run with' "$TMP/test.log" | tail -1)"
  calm
  say "retrying (load $(sysctl -n vm.loadavg))"
  run_tests "$@" || {
    tail -30 "$TMP/test.log"
    return 1
  }
}
tests_pass DOWNLINK_TEST_TORLNK="$TMP/node_modules/.bin/torlnk" || fail "Downlink tests fail against $LATEST"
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
REBASE="torlink $VER needs a manual rebase of the file picking patch."
for PATCH in "$WORK/repo"/engine/patches/*.patch; do
  [ -f "$PATCH" ] || continue
  git -C "$TMP/src" apply --check "$PATCH" || notice rebase "$REBASE" 1
done
say "engine/patches apply to torlink v$VER ($TAG_COMMIT)"

# yt-dlp check: runs whenever engine/versions.env pins YTDLP_VERSION.
ytdlp_notice() {
  local key
  key="$YTDLP_LATEST $1 $(git -C "$WORK/repo" rev-parse --short HEAD)"
  say "$2"
  if [ "$(cat "$WORK/last-ytdlp-notice" 2>/dev/null)" = "$key" ]; then
    say "(yt-dlp notified already)"
  else
    osascript -e "display notification \"$2\" with title \"Downlink yt-dlp check\"" >/dev/null 2>&1 || true
    echo "$key" >"$WORK/last-ytdlp-notice"
  fi
  return "$3"
}

check_ytdlp() {
  local ytdlp_pin ytdlp_json ytdlp_newest ytdlp_url sums_url want_sha
  ytdlp_pin="$(sed -n 's/^YTDLP_VERSION=//p' "$WORK/repo/engine/versions.env")"
  [ -n "$ytdlp_pin" ] || return 0
  ytdlp_json="$(curl -fsSL "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest" 2>/dev/null)" || {
    say "yt-dlp check skipped: could not query GitHub releases"
    return 0
  }
  YTDLP_LATEST="$(printf '%s' "$ytdlp_json" | sed -n 's/.*"tag_name": *"\([^"]*\)".*/\1/p' | head -1)"
  [ -n "$YTDLP_LATEST" ] || { say "yt-dlp check skipped: missing tag_name"; return 0; }
  ytdlp_newest="$(printf '%s\n%s\n' "$ytdlp_pin" "$YTDLP_LATEST" | sort -V | tail -1)"
  if [ "$YTDLP_LATEST" = "$ytdlp_pin" ] || [ "$ytdlp_newest" != "$YTDLP_LATEST" ]; then
    say "yt-dlp pin is current ($ytdlp_pin)"
    return 0
  fi
  say "checking newer yt-dlp $YTDLP_LATEST (pinned: $ytdlp_pin)"
  mkdir -p "$TMP/ytdlp"
  ytdlp_url="https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_LATEST/yt-dlp_macos"
  sums_url="https://github.com/yt-dlp/yt-dlp/releases/download/$YTDLP_LATEST/SHA2-256SUMS"
  curl -fsSL -o "$TMP/ytdlp/SHA2-256SUMS" "$sums_url" || { ytdlp_notice fail "yt-dlp $YTDLP_LATEST checksums could not be downloaded." 1; return $?; }
  curl -fsSL -o "$TMP/ytdlp/yt-dlp_macos" "$ytdlp_url" || { ytdlp_notice fail "yt-dlp $YTDLP_LATEST binary could not be downloaded." 1; return $?; }
  want_sha="$(awk '/[[:space:]]yt-dlp_macos$/ { print $1; exit }' "$TMP/ytdlp/SHA2-256SUMS")"
  [ -n "$want_sha" ] || { ytdlp_notice fail "yt-dlp $YTDLP_LATEST SHA2-256SUMS missing yt-dlp_macos." 1; return $?; }
  "$WORK/repo/scripts/verify-sha256.sh" "$TMP/ytdlp/yt-dlp_macos" "$want_sha" || {
    ytdlp_notice fail "yt-dlp $YTDLP_LATEST failed SHA-256 verification." 1
    return $?
  }
  chmod +x "$TMP/ytdlp/yt-dlp_macos"
  "$TMP/ytdlp/yt-dlp_macos" --ignore-config --version >/dev/null 2>&1 \
    && "$TMP/ytdlp/yt-dlp_macos" --ignore-config --help >/dev/null 2>&1 || {
    ytdlp_notice fail "yt-dlp $YTDLP_LATEST self-check failed." 1
    return $?
  }
  tests_pass DOWNLINK_YTDLP="$TMP/ytdlp/yt-dlp_macos" || {
    ytdlp_notice fail "yt-dlp $YTDLP_LATEST fails Downlink tests." 1
    return $?
  }
  ytdlp_notice ready "yt-dlp $YTDLP_LATEST is compatible with Downlink (pinned: $ytdlp_pin)." 0
}

YTDLP_STATUS=0
check_ytdlp || YTDLP_STATUS=$?

PIN="$(sed -n 's/.*"torlnk": "\([^"]*\)".*/\1/p' engine/package.json)"
[ -n "$PIN" ] || fail "could not read the torlnk pin in engine/package.json"
NEWEST="$(printf '%s\n%s\n' "$PIN" "$VER" | sort -V | tail -1)"
[ "$VER" != "$PIN" ] && [ "$NEWEST" = "$VER" ] || { say "pin is current ($PIN)"; exit "$YTDLP_STATUS"; }
# The engine the next release would ship, in this clone's own build cache: the default cache's
# engine/current is what the working copy builds and tests with.
export DOWNLINK_BUILD_CACHE="$WORK/build"
say "preparing torlink $VER (pinned: $PIN)"
scripts/bump-engine.sh "$VER" >"$TMP/bump.log" 2>&1 || {
  tail -20 "$TMP/bump.log"
  grep -q "no longer apply" "$TMP/bump.log" && notice rebase "$REBASE" 1
  fail "could not pin torlink $VER"
}
scripts/torlink-src.sh test >"$TMP/src.log" 2>&1 || {
  tail -30 "$TMP/src.log"
  notice torlink-tests "torlink $VER takes the patch but torlink's own tests fail." 1
}
ARCHS="$(uname -m)" scripts/make-engine.sh >"$TMP/engine.log" 2>&1 || {
  tail -30 "$TMP/engine.log"
  fail "could not build the torlink $VER engine"
}
tests_pass || notice app-tests "torlink $VER takes the patch but Downlink's tests fail." 1
say "next: scripts/bump-engine.sh $VER in the working copy, bump APP_VERSION, scripts/make-release.sh"
notice ready "torlink $VER is ready for a Downlink release. The patch applies and all tests pass." 0
