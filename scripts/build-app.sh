#!/bin/sh
# Assemble the app from the SwiftPM build and the staged engine, then ad-hoc sign it.
#   scripts/build-app.sh debug    -> build.nosync/Torlink (Debug).app  (this Mac's arch)
#   scripts/build-app.sh release  -> build.nosync/Torlink.app          (universal; ARCHS=arm64 for thin)
# The engine (node, npm, the torlnk payload, licences) comes from scripts/make-engine.sh.
# It is assembled and signed in the build cache, because iCloud's file provider tags folders
# under ~/Documents (build.nosync included) and codesign refuses to sign over those tags;
# the signed copy then goes to build.nosync. Nothing here launches the app.
set -eu

config="${1:-debug}"
root="$(cd "$(dirname "$0")/.." && pwd)"
. "$root/engine/versions.env"
base_id="com.executerelentless.torlink"

case "$config" in
  debug)   name="Torlink (Debug)"; bundle_id="$base_id.debug"; archs="$(uname -m)" ;;
  release) name="Torlink";         bundle_id="$base_id";       archs="${ARCHS:-arm64 x86_64}" ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 2 ;;
esac

if pgrep -f 'Torlink \(Debug\)\.app/Contents/MacOS/Torlink' >/dev/null || pgrep -f 'Torlink\.app/Contents/MacOS/Torlink' >/dev/null; then
  echo "build-app: Torlink is running; quit it first" >&2
  exit 1
fi

engine="$(ARCHS="$archs" "$root/scripts/make-engine.sh")"

cd "$root"
arch_flags=""
[ "$config" = release ] && for arch in $archs; do arch_flags="$arch_flags --arch $arch"; done
# shellcheck disable=SC2086
swift build -c "$config" --product Torlink $arch_flags
# shellcheck disable=SC2086
bin_dir="$(swift build -c "$config" --product Torlink $arch_flags --show-bin-path)"

cache="${TORLINK_BUILD_CACHE:-$HOME/Library/Caches/Torlink/build}"
app="$cache/app/$name.app"
out="$root/build.nosync/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Helpers" "$app/Contents/Resources"
cp "$bin_dir/Torlink" "$app/Contents/MacOS/Torlink"
cp "$root/Support/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
# APFS clones: the 240 MB of node and payload cost no extra disk.
cp -c "$engine/Helpers/node" "$app/Contents/Helpers/node"
cp -cR "$engine/Resources/engine" "$engine/Resources/npm" "$engine/Resources/licenses" "$app/Contents/Resources/"
sed -e "s/@BUNDLE_ID@/$bundle_id/" \
    -e "s/@APP_NAME@/$name/" \
    -e "s/@VERSION@/$APP_VERSION/" \
    -e "s/@BUILD@/$APP_BUILD/" \
    "$root/Support/Info.plist.template" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist" >/dev/null

# Signing order: the native addons ad-hoc, node untouched (it keeps its nodejs.org
# Developer ID signature), then the app itself without --deep or hardened runtime.
xattr -cr "$app"
find "$app/Contents/Resources/engine" -type f -name '*.node' -exec codesign --force --sign - --timestamp=none {} +
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$root/build.nosync"
rm -rf "$out"
cp -cR "$app" "$out"
# Not --strict here: the file provider tags this folder within moments, and strict calls the
# tag detritus. The strict check above is on the copy that goes into the DMG.
codesign --verify --deep "$out"
echo "$out"
