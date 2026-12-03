#!/bin/bash
# Builds "Media Converter.app" (native Apple Silicon / arm64) into ./build.
# Usage: scripts/build_app.sh [--install]   (--install copies the app to /Applications)
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Media Converter"
BUNDLE_ID="local.mediaconverter.app"
VERSION="1.0.0"
OUT="build/$APP_NAME.app"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN/MediaConverter" "$OUT/Contents/MacOS/MediaConverter"
cp "$BIN/mediaconvert" "$OUT/Contents/MacOS/mediaconvert"

# Icon
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET"
swift scripts/make_icon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET"

doc_type() { # name role utis...
    local name="$1" role="$2"; shift 2
    printf '    <dict>\n      <key>CFBundleTypeName</key><string>%s</string>\n      <key>CFBundleTypeRole</key><string>%s</string>\n      <key>LSHandlerRank</key><string>Alternate</string>\n      <key>LSItemContentTypes</key>\n      <array>\n' "$name" "$role"
    for u in "$@"; do printf '        <string>%s</string>\n' "$u"; done
    printf '      </array>\n    </dict>\n'
}

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>MediaConverter</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>LSArchitecturePriority</key><array><string>arm64</string></array>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>CFBundleDocumentTypes</key>
  <array>
$(doc_type "Audio" "Viewer" public.audio public.mp3 org.xiph.flac public.mpeg-4-audio com.apple.m4a-audio public.aiff-audio com.microsoft.waveform-audio com.apple.coreaudio-format)
$(doc_type "Video" "Viewer" public.movie public.mpeg-4 com.apple.quicktime-movie com.apple.m4v-video public.3gpp public.avchd-mpeg-2-transport-stream)
$(doc_type "Folder or archive" "Viewer" public.folder public.zip-archive)
  </array>
</dict>
</plist>
PLIST

codesign --force --sign - --timestamp=none "$OUT/Contents/MacOS/mediaconvert"
codesign --force --sign - --timestamp=none "$OUT"
echo "Built $OUT ($(lipo -archs "$OUT/Contents/MacOS/MediaConverter"))"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$OUT" "/Applications/$APP_NAME.app"
    echo "Installed /Applications/$APP_NAME.app"
fi
