#!/bin/sh
# Build the release DMG, its checksum and (universal only) the signed update.json into
# build.nosync/; never publishes anything.
#   scripts/make-release.sh [--notes-file <path>]   universal (arm64 + x86_64), what the updater installs
#   ARCHS=arm64 scripts/make-release.sh             thin, smaller download, Apple silicon only; no update.json
# The update signing key comes from the login keychain (scripts/make-update-key.sh), or from
# DOWNLINK_UPDATE_KEY_FILE. Every release must bump APP_VERSION in engine/versions.env.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/engine/versions.env"
cache="${DOWNLINK_BUILD_CACHE:-$HOME/Library/Caches/Downlink/build}"
service="downlink-update-signing-key"
key_file="${DOWNLINK_UPDATE_KEY_FILE:-}"

notes=""
while [ $# -gt 0 ]; do
  case "$1" in
    --notes-file) [ $# -ge 2 ] || { echo "make-release: --notes-file needs a path" >&2; exit 2; }
                  notes="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift 2 ;;
    *) echo "usage: $0 [--notes-file <path>]" >&2; exit 2 ;;
  esac
done
[ -z "$notes" ] || [ -f "$notes" ] || { echo "make-release: no notes file at $notes" >&2; exit 1; }

if pgrep -f 'Downlink \(Debug\)\.app/Contents/MacOS/Downlink' >/dev/null || pgrep -f 'Downlink\.app/Contents/MacOS/Downlink' >/dev/null; then
  echo "make-release: Downlink is running; quit it first" >&2
  exit 1
fi

archs="${ARCHS:-arm64 x86_64}"
universal=""
[ "$archs" = "arm64 x86_64" ] && universal=1
# A rehearsal key makes an update.json that shipped apps refuse; never let it reach a real release.
if [ -n "${DOWNLINK_UPDATE_EXTRA_TRUST:-}" ] && [ -z "$key_file" ]; then
  echo "make-release: DOWNLINK_UPDATE_EXTRA_TRUST is for rehearsals with DOWNLINK_UPDATE_KEY_FILE; unset it for a release" >&2
  exit 1
fi

# The updater only trusts a signed update.json, so check for the key before the long build.
read_key() { if [ -n "$key_file" ]; then cat "$key_file"; else security find-generic-password -s "$service" -w; fi; }
if [ -n "$universal" ]; then
  if [ -n "$key_file" ]; then
    [ -r "$key_file" ] || { echo "make-release: can't read DOWNLINK_UPDATE_KEY_FILE ($key_file)" >&2; exit 1; }
  elif ! security find-generic-password -s "$service" >/dev/null 2>&1; then
    echo "make-release: no update signing key. Run scripts/make-update-key.sh once (owner-approved)," >&2
    echo "  or set DOWNLINK_UPDATE_KEY_FILE to the key file." >&2
    exit 1
  fi
fi
ARCHS="$archs" "$root/scripts/build-app.sh" release >/dev/null
# The copy signed off iCloud; build.nosync's copy carries the file provider's folder tags.
app="$cache/app/Downlink.app"
codesign --verify --deep --strict "$app"
codesign -dv "$app/Contents/Helpers/node" 2>&1 | grep -q '^TeamIdentifier=HX7739G8FX$' \
  || echo "make-release: WARNING: Helpers/node is not nodejs.org-signed (ad-hoc fallback); expect firewall prompts" >&2

# The bundled engine answers on every slice this Mac can run.
want="$(sed -n 's/.*"torlnk": *"\([^"]*\)".*/\1/p' "$app/Contents/Resources/engine/engine.json")"
[ -n "$want" ] || { echo "make-release: no torlnk version in engine.json" >&2; exit 1; }
state="$(mktemp -d)"
trap 'rm -rf "$state"' EXIT
for arch in $(lipo -archs "$app/Contents/Helpers/node"); do
  if [ "$arch" = x86_64 ] && ! arch -x86_64 /usr/bin/true 2>/dev/null; then
    echo "make-release: no Rosetta, x86_64 slice not run" >&2
    continue
  fi
  got="$(env -i PATH="$app/Contents/Helpers:/usr/bin:/bin" HOME="$HOME" TORLINK_STATE_DIR="$state" \
    TORLINK_NO_UPDATE_CHECK=1 TORLINK_NO_WEBRTC=1 \
    arch "-$arch" "$app/Contents/Helpers/node" "$app/Contents/Resources/engine/node_modules/torlnk/dist/cli.cjs" --version 2>/dev/null)"
  case "$got" in *"$want"*) echo "make-release: $arch: $got" >&2 ;; *) echo "make-release: $arch --version gave '$got'" >&2; exit 1 ;; esac
done

# Bundled music helpers (yt-dlp and LGPL ffmpeg) answer on every slice this Mac can run.
for arch in $(lipo -archs "$app/Contents/Helpers/ffmpeg"); do
  if [ "$arch" = x86_64 ] && ! arch -x86_64 /usr/bin/true 2>/dev/null; then
    continue
  fi
  arch "-$arch" "$app/Contents/Helpers/ffmpeg" -version >/dev/null 2>&1 || { echo "make-release: ffmpeg $arch failed" >&2; exit 1; }
  arch "-$arch" "$app/Contents/Helpers/yt-dlp" --version >/dev/null 2>&1 || { echo "make-release: yt-dlp $arch failed" >&2; exit 1; }
done

suffix=""
[ "$archs" = "arm64" ] && suffix="-arm64"
name="Downlink-$APP_VERSION$suffix"
stage="$cache/dmg/$name"
rm -rf "$stage" && mkdir -p "$stage"
cp -cR "$app" "$stage/"
ln -s /Applications "$stage/Applications"
cp "$root/Support/How to open.txt" "$stage/"
dmg="$cache/dmg/$name.dmg"
rm -f "$dmg"
hdiutil create -quiet -volname "Downlink $APP_VERSION" -srcfolder "$stage" -fs HFS+ -format ULMO "$dmg"
hdiutil verify -quiet "$dmg"

mkdir -p "$root/build.nosync"
cp "$dmg" "$root/build.nosync/$name.dmg"
(cd "$root/build.nosync" && shasum -a 256 "$name.dmg" > "$name.dmg.sha256")
rm -rf "$stage" "$dmg"

assets="\"build.nosync/$name.dmg\" \"build.nosync/$name.dmg.sha256\""
if [ -n "$universal" ]; then
  swift build --package-path "$root" --product bundletool >/dev/null
  tool="$(swift build --package-path "$root" --show-bin-path)/bundletool"
  min_os="$(sed -n '/LSMinimumSystemVersion/{n;s/.*<string>\(.*\)<\/string>.*/\1/p;}' "$root/Support/Info.plist.template")"
  # Piped, so the private key is never in a command line or a file of ours. update-sign checks
  # the result with the app's own verifier and fails if UpdateTrust.publicKeys wouldn't accept it.
  rm -f "$root/build.nosync/update.json"
  read_key | "$tool" update-sign --dmg "$root/build.nosync/$name.dmg" --version "$APP_VERSION" --build "$APP_BUILD" \
    --min-os "$min_os" ${notes:+--notes "$notes"} --out "$root/build.nosync/update.json"
  assets="$assets \"build.nosync/update.json\""
fi

echo "$root/build.nosync/$name.dmg"
cat "$root/build.nosync/$name.dmg.sha256"
echo
echo "To publish (not run):"
echo "  gh release create v$APP_VERSION $assets --notes-file ${notes:-<notes.md>} --repo ExecuteRelentless/downlink"
