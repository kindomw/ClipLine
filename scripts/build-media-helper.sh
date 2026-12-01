#!/bin/bash
# Build a small offline codec helper for containers AVFoundation cannot read.
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/.build/media-codec"
version=8.1.4
archive="ffmpeg-$version.tar.xz"
mkdir -p "$cache"
cd "$cache"
if [[ ! -f "$archive" ]]; then
  curl -fsSL --retry 2 "https://ffmpeg.org/releases/$archive" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
echo "8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac  $archive" | shasum -a 256 -c -
[[ -d "ffmpeg-$version" ]] || tar -xf "$archive"
for arch in arm64 x86_64; do
  dir="$cache/$version-$arch"
  mkdir -p "$dir"
  (
    cd "$dir"
    if [[ ! -f ffbuild/config.mak || "$OLDPWD/../../scripts/build-media-helper.sh" -nt ffbuild/config.mak ]]; then
      "$cache/ffmpeg-$version/configure" --arch="$arch" --target-os=darwin --enable-cross-compile \
        --cc="clang -arch $arch -mmacosx-version-min=14.0" --disable-everything --disable-autodetect \
        --disable-asm --disable-network --disable-doc --disable-debug --disable-ffprobe --enable-ffmpeg \
        --enable-protocol=file,pipe --enable-demuxer=matroska,avi,mov \
        --enable-decoder=h264,hevc,mpeg4,mpeg2video,mjpeg,msmpeg4v3,vp8,vp9,av1,aac,mp3,opus,vorbis,flac,ac3,pcm_s16le \
        --enable-parser=h264,hevc,mpeg4video,mpegaudio,aac,vp9,av1 \
        --enable-videotoolbox --enable-encoder=png,h264_videotoolbox,mpeg4,aac --enable-filter=scale,format,aresample,aformat \
        --enable-muxer=image2pipe,mp4 --enable-zlib
    fi
    make -j8 ffmpeg
  )
done
lipo -create "$cache/$version-arm64/ffmpeg" "$cache/$version-x86_64/ffmpeg" -output "$cache/ClipLineMedia"
