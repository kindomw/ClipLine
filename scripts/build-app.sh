#!/bin/bash
# Builds ClipLine.app into ./build without needing Xcode.
# Usage: scripts/build-app.sh [debug|release] [swift build options]
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
if [ "$#" -gt 0 ]; then shift; fi
DESTINATION="build/ClipLine.app"
VERSION="1.0.0-beta.3"

# Builds one architecture and prints the binary's path.
# The Command Line Tools for macOS 27 ship an SDK whose SwiftUI needs a macro
# plugin they do not include. If the default SDK fails, fall back to the
# newest macOS 26 SDK installed alongside it.
build_arch() {
  local arch="$1"
  local triple="$arch-apple-macosx14.0"
  shift
  if [ -z "${SDKROOT:-}" ] && ! swift build -c "$CONFIG" --triple "$triple" "$@" >&2; then
    FALLBACK="$(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1)"
    if [ -z "$FALLBACK" ]; then exit 1; fi
    echo "Retrying with $FALLBACK" >&2
    export SDKROOT="$FALLBACK"
  fi
  if [ -n "${SDKROOT:-}" ]; then swift build -c "$CONFIG" --triple "$triple" "$@" >&2; fi
  cp "$(swift build -c "$CONFIG" --triple "$triple" "$@" --show-bin-path)/ClipLine" "$OUT/ClipLine-$arch"
}

# A universal binary, so it runs on Apple silicon and on Intel Macs, from
# macOS 14 Sonoma onwards.
OUT="$(mktemp -d)"
APP="$OUT/ClipLine.app"
trap 'rm -rf "$OUT"' EXIT
build_arch arm64 "$@"
build_arch x86_64 "$@"
lipo -create "$OUT/ClipLine-arm64" "$OUT/ClipLine-x86_64" -output "$OUT/ClipLine"
BIN="$OUT/ClipLine"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ClipLine"
cp LICENSE "$APP/Contents/Resources/LICENSE"

scripts/build-media-helper.sh
cp .build/media-codec/ClipLineMedia "$APP/Contents/MacOS/"
codesign --force --sign - "$APP/Contents/MacOS/ClipLineMedia"
cp .build/media-codec/ffmpeg-8.1.4/COPYING.LGPLv2.1 "$APP/Contents/Resources/FFmpeg-LICENSE"
cp scripts/build-media-helper.sh "$APP/Contents/Resources/"
# Keep the exact corresponding helper source alongside the distributable bundle.
mkdir -p build
cp .build/media-codec/ffmpeg-8.1.4.tar.xz build/

# Render the original ClipLine application artwork at app-icon sizes.
swiftc -parse-as-library Sources/ClipLine/{BrandIcon,Localization}.swift scripts/render-icon.swift -o "$OUT/render-icon"
"$OUT/render-icon" "$OUT/ClipLine.png"
ICONSET="$OUT/ClipLine.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$OUT/ClipLine.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" "$OUT/ClipLine.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/ClipLine.icns"

# Translations: one folder per language, listed in Info.plist so macOS knows
# which languages the app speaks.
LANGUAGES=""
for dir in Sources/ClipLine/Resources/*.lproj; do
  cp -R "$dir" "$APP/Contents/Resources/"
  LANGUAGES="$LANGUAGES<string>$(basename "$dir" .lproj)</string>"
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>ClipLine</string>
  <key>CFBundleDisplayName</key><string>ClipLine</string>
  <key>CFBundleIdentifier</key><string>local.clipline.ClipLine</string>
  <key>CFBundleExecutable</key><string>ClipLine</string>
  <key>CFBundleIconFile</key><string>ClipLine.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>7</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array>${LANGUAGES}</array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDesktopFolderUsageDescription</key>
  <string>ClipLine watches the folder where macOS saves your screenshots so it can hang them on the line.</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>ClipLine watches the folder you chose so it can hang new images on the line.</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>ClipLine watches the folder you chose so it can hang new images on the line.</string>
  <key>NSServices</key>
  <array>
    <dict>
      <key>NSMenuItem</key><dict><key>default</key><string>Hang on ClipLine</string></dict>
      <key>NSMessage</key><string>hangOnLine</string>
      <key>NSPortName</key><string>ClipLine</string>
      <key>NSRequiredContext</key><dict/>
      <key>NSSendFileTypes</key><array><string>public.image</string><string>public.movie</string><string>public.video</string><string>org.matroska.mkv</string></array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# Sign development builds ad hoc.
codesign --force --sign - "$APP"
mkdir -p build
rm -rf "$DESTINATION"
mv "$APP" "$DESTINATION"
echo "Built $DESTINATION"
