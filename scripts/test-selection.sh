#!/bin/bash
# Native checks without XCTest or the system clipboard. Watchers use only
# generated files in private test folders.
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clipline-selection.XXXXXX")"
trap 'rm -rf "$CHECK_DIR"' EXIT
CHECK_APP="$CHECK_DIR/SelectionChecks.app"
mkdir -p "$CHECK_APP/Contents/MacOS" "$CHECK_APP/Contents/Resources" "$CHECK_DIR/files"
scripts/build-media-helper.sh
cp .build/media-codec/ClipLineMedia "$CHECK_APP/Contents/MacOS/"
# The video fixtures are not checked in: scripts/fixtures is gitignored.
# Make a one-second red clip in every container the checks hang, so the
# previews have real bytes to decode.
mkdir -p scripts/fixtures
swiftc -parse-as-library scripts/make-fixtures.swift -o "$CHECK_DIR/make-fixtures"
for ext in mp4 mov m4v; do
    "$CHECK_DIR/make-fixtures" "$CHECK_DIR/files/media.$ext"
done
# avi and mkv have no AVAssetWriter file type, so the helper remuxes the mp4.
# The helper only muxes mov, mp4 and image2pipe, so both get the mov muxer.
for ext in avi mkv; do
    .build/media-codec/ClipLineMedia -nostdin -v error -i "$CHECK_DIR/files/media.mp4" \
        -map 0:v:0 -c:v mpeg4 -f mov -y "$CHECK_DIR/files/media.$ext"
done
cp "$CHECK_DIR/files"/media.* scripts/fixtures/
cp -R Sources/ClipLine/Resources/en.lproj "$CHECK_APP/Contents/Resources/"
cat > "$CHECK_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.clipline.selection-checks</string>
<key>CFBundleExecutable</key><string>SelectionChecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
SOURCES=()
for source in Sources/ClipLine/*.swift; do
    case "$(basename "$source")" in main.swift|Inbox.swift) continue ;; esac
    SOURCES+=("$source")
done
swiftc -module-name ClipLine -target "$(uname -m)-apple-macosx14.0" -parse-as-library "${SOURCES[@]}" \
    scripts/test-selection.swift scripts/test-clipboard.swift scripts/test-phase-two.swift scripts/test-phase-three.swift \
    -o "$CHECK_APP/Contents/MacOS/SelectionChecks"
"$CHECK_APP/Contents/MacOS/SelectionChecks" "$CHECK_DIR/files"
"$CHECK_APP/Contents/MacOS/SelectionChecks" "$CHECK_DIR/files" --drag-attachment
