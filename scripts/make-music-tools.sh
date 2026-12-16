#!/bin/sh
# Stage the bundled Music tools in the build cache, laid out like the app's Contents/:
#   Helpers/yt-dlp                               official yt-dlp_macos universal binary
#   Helpers/ffmpeg                               LGPLv2.1 static FFmpeg + LAME, lipo'd for ARCHS
#   Resources/music/music-tools.json             pinned versions and archs
#   Resources/licenses/YTDLP-LICENSE.txt
#   Resources/licenses/YTDLP-THIRD_PARTY_LICENSES.txt
#   Resources/licenses/FFMPEG-COPYING.LGPLv2.1.txt
#   Resources/licenses/FFMPEG-NOTICES.txt
#   Resources/licenses/MUSIC_THIRD_PARTY_NOTICES.txt
# ARCHS="arm64 x86_64" (default) or a single arch. Prints the staged folder; the newest is
# also <cache>/music-tools/current. Reuses a finished stage with the same inputs.
set -eu
. "$(dirname "$0")/engine-lib.sh"

archs="${ARCHS:-arm64 x86_64}"
key="$( { grep -E '^(YTDLP_|FFMPEG_|LAME_)' "$mac/engine/versions.env"; \
          cat "$mac/scripts/make-music-tools.sh" "$mac/scripts/engine-lib.sh"; echo "$archs"; } \
        | /usr/bin/shasum -a 256 | cut -c1-16)"
out="$cache/music-tools/$key"
mkdir -p "$cache/music-tools" "$cache/downloads"
if [ -f "$out/.complete" ]; then
  ln -sfn "$key" "$cache/music-tools/current"
  echo "$out"
  exit 0
fi

fetch_verified() {
  file="$1"; url="$2"; sha="$3"
  target="$cache/downloads/$file"
  if [ ! -f "$target" ]; then
    log "downloading $file"
    /usr/bin/curl -fsSL --retry 3 -o "$target.part" "$url" || return 1
    mv "$target.part" "$target"
  fi
  if ! "$mac/scripts/verify-sha256.sh" "$target" "$sha"; then
    rm -f "$target"
    return 1
  fi
  echo "$target"
}

ytdlp_bin="$(fetch_verified "yt-dlp_macos-$YTDLP_VERSION" "$YTDLP_REPO/releases/download/$YTDLP_VERSION/yt-dlp_macos" "$YTDLP_SHA256")"
ytdlp_lic="$(fetch_verified "yt-dlp-LICENSE-$YTDLP_VERSION.txt" "https://raw.githubusercontent.com/yt-dlp/yt-dlp/$YTDLP_VERSION/LICENSE" "$YTDLP_LICENSE_SHA256")"
ytdlp_tp="$(fetch_verified "yt-dlp-THIRD_PARTY_LICENSES-$YTDLP_VERSION.txt" "https://raw.githubusercontent.com/yt-dlp/yt-dlp/$YTDLP_VERSION/THIRD_PARTY_LICENSES.txt" "$YTDLP_THIRDPARTY_SHA256")"
ffmpeg_tar="$(fetch_verified "ffmpeg-$FFMPEG_VERSION.tar.xz" "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" "$FFMPEG_SHA256")"
lame_tar="$(fetch_verified "lame-$LAME_VERSION.tar.gz" "https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz" "$LAME_SHA256")"

stage="$cache/music-tools/.stage-$key"
build_tmp="$cache/music-tools/.build-$key"
rm -rf "$stage" "$build_tmp"
mkdir -p "$stage/Helpers" "$stage/Resources/music" "$stage/Resources/licenses" "$build_tmp"
trap 'rm -rf "$build_tmp"' EXIT

ncpu="$(/usr/sbin/sysctl -n hw.ncpu)"
ff_flags_common="--disable-gpl --disable-nonfree --disable-version3 --disable-shared --enable-static --disable-doc --disable-debug --disable-autodetect --disable-programs --enable-ffmpeg --disable-network --disable-devices --disable-x86asm --disable-everything --enable-zlib --enable-audiotoolbox --enable-libmp3lame --enable-protocol=file,pipe --enable-demuxer=mov,mp4,m4a,matroska,webm,ogg,mp3,aac,flac,wav,image2,image2pipe,mjpeg,png_pipe,webp_pipe --enable-muxer=mp4,ipod,mp3,adts --enable-decoder=aac,aac_at,mp3,mp3float,opus,vorbis,flac,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,mjpeg,png,webp --enable-encoder=aac,aac_at,libmp3lame,mjpeg,png --enable-parser=aac,mpegaudio,opus,vorbis,flac,mjpeg,png,webp --enable-bsf=aac_adtstoasc --enable-filter=aresample,aformat,anull,acopy,format,scale,null"

set --
for arch in $archs; do
  prefix="$build_tmp/prefix-$arch"
  lame_src="$build_tmp/lame-$arch"
  ff_src="$build_tmp/ffmpeg-$arch"
  mkdir -p "$prefix" "$lame_src" "$ff_src"

  log "building lame $LAME_VERSION ($arch)"
  /usr/bin/tar -xzf "$lame_tar" -C "$lame_src" --strip-components 1
  host="x86_64-apple-darwin"
  [ "$arch" = "arm64" ] && host="aarch64-apple-darwin"
  (
    cd "$lame_src"
    CFLAGS="-arch $arch -mmacosx-version-min=15.0 -O2" \
    LDFLAGS="-arch $arch -mmacosx-version-min=15.0" \
    ./configure --host="$host" --prefix="$prefix" --enable-static --disable-shared --disable-frontend --disable-decoder >/dev/null
    /usr/bin/make -j"$ncpu" >/dev/null
    /usr/bin/make install >/dev/null
  )

  log "building LGPL ffmpeg $FFMPEG_VERSION ($arch)"
  /usr/bin/tar -xJf "$ffmpeg_tar" -C "$ff_src" --strip-components 1
  (
    cd "$ff_src"
    ./configure \
      --prefix="$prefix" \
      --enable-cross-compile \
      --arch="$arch" \
      --target-os=darwin \
      --cc="clang -arch $arch" \
      --cxx="clang++ -arch $arch" \
      --extra-cflags="-arch $arch -mmacosx-version-min=15.0 -O2 -I$prefix/include" \
      --extra-ldflags="-arch $arch -mmacosx-version-min=15.0 -L$prefix/lib" \
      $ff_flags_common >/dev/null
    /usr/bin/make -j"$ncpu" >/dev/null
    /usr/bin/make install >/dev/null
  )
  [ -f "$build_tmp/COPYING.LGPLv2.1" ] || cp "$ff_src/COPYING.LGPLv2.1" "$build_tmp/COPYING.LGPLv2.1"
  set -- "$@" "$prefix/bin/ffmpeg"
done

if [ $# -eq 1 ]; then
  cp "$1" "$stage/Helpers/ffmpeg"
else
  /usr/bin/lipo -create "$@" -output "$stage/Helpers/ffmpeg"
fi
/usr/bin/strip -x "$stage/Helpers/ffmpeg"
chmod 755 "$stage/Helpers/ffmpeg"

# Ensure ffmpeg has no non-system dynamic library references (e.g. Homebrew).
if /usr/bin/otool -L "$stage/Helpers/ffmpeg" | /usr/bin/grep -E '/opt/homebrew|/usr/local' >/dev/null 2>&1; then
  log "ERROR: ffmpeg links against non-system libraries"
  /usr/bin/otool -L "$stage/Helpers/ffmpeg" >&2
  exit 1
fi

cp "$ytdlp_bin" "$stage/Helpers/yt-dlp"
chmod 755 "$stage/Helpers/yt-dlp"

# Write music-tools.json
archs_json="$(printf '"%s",' $archs | sed 's/,$//')"
printf '{"archs":[%s],"ffmpeg":"%s","lame":"%s","ytDlp":"%s"}\n' \
  "$archs_json" "$FFMPEG_VERSION" "$LAME_VERSION" "$YTDLP_VERSION" \
  > "$stage/Resources/music/music-tools.json"

# Licences and notices
cp "$ytdlp_lic" "$stage/Resources/licenses/YTDLP-LICENSE.txt"
cp "$ytdlp_tp" "$stage/Resources/licenses/YTDLP-THIRD_PARTY_LICENSES.txt"
cp "$build_tmp/COPYING.LGPLv2.1" "$stage/Resources/licenses/FFMPEG-COPYING.LGPLv2.1.txt"

cat > "$stage/Resources/licenses/FFMPEG-NOTICES.txt" <<EOF
FFmpeg $FFMPEG_VERSION + LAME $LAME_VERSION (LGPL v2.1)

FFmpeg ($FFMPEG_VERSION) and LAME ($LAME_VERSION) are bundled as a standalone
command-line executable (Contents/Helpers/ffmpeg) compiled strictly under
LGPL v2.1 (--disable-gpl --disable-nonfree --disable-version3).

Pinned source tarballs:
  FFmpeg: https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz
          sha256: $FFMPEG_SHA256
  LAME:   https://downloads.sourceforge.net/project/lame/lame/$LAME_VERSION/lame-$LAME_VERSION.tar.gz
          sha256: $LAME_SHA256

Configure flags:
  $ff_flags_common

See FFMPEG-COPYING.LGPLv2.1.txt for the full LGPL v2.1 licence text.
EOF

{
  echo
  echo "========================================================================"
  echo "yt-dlp $YTDLP_VERSION (The Unlicense)"
  echo "Source: $YTDLP_REPO (tag $YTDLP_VERSION)"
  echo "sha256 (yt-dlp_macos): $YTDLP_SHA256"
  echo
  cat "$ytdlp_lic"
  echo
  echo "Bundled third-party notices for yt-dlp:"
  cat "$ytdlp_tp"
  echo
  echo "========================================================================"
  echo "FFmpeg $FFMPEG_VERSION & LAME $LAME_VERSION (LGPL-2.1-or-later)"
  echo
  cat "$stage/Resources/licenses/FFMPEG-NOTICES.txt"
  echo
  cat "$build_tmp/COPYING.LGPLv2.1"
} > "$stage/Resources/licenses/MUSIC_THIRD_PARTY_NOTICES.txt"

touch "$stage/.complete"
rm -rf "$out"
mv "$stage" "$out"
ln -sfn "$key" "$cache/music-tools/current"
echo "$out"
