#!/bin/sh
# Assemble Torlink.app from the SwiftPM build and ad-hoc sign it.
#   scripts/build-app.sh debug    -> build/Torlink (Debug).app  (com.executerelentless.torlink.debug)
#   scripts/build-app.sh release  -> build/Torlink.app          (com.executerelentless.torlink)
set -eu

config="${1:-debug}"
root="$(cd "$(dirname "$0")/.." && pwd)"
version="1.0.0"
build="1"
base_id="com.executerelentless.torlink"

case "$config" in
  debug)   name="Torlink (Debug)"; bundle_id="$base_id.debug" ;;
  release) name="Torlink";         bundle_id="$base_id" ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 2 ;;
esac

cd "$root"
swift build -c "$config" --product Torlink
bin_dir="$(swift build -c "$config" --show-bin-path)"

app="$root/build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/Torlink" "$app/Contents/MacOS/Torlink"
if [ -f "$root/Support/AppIcon.icns" ]; then
  cp "$root/Support/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
fi
sed -e "s/@BUNDLE_ID@/$bundle_id/" \
    -e "s/@APP_NAME@/$name/" \
    -e "s/@VERSION@/$version/" \
    -e "s/@BUILD@/$build/" \
    "$root/Support/Info.plist.template" > "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist" >/dev/null

codesign --force --sign - --timestamp=none "$app"
echo "$app"
