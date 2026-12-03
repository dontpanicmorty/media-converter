#!/bin/bash
# Builds "Media Converter.app" (native Apple Silicon / arm64) into ./build.
# Usage: scripts/build_app.sh [--install]   (--install copies the app to /Applications)
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Media Converter"
BUNDLE_ID="local.mediaconverter.app"
VERSION="1.0.0"
OUT="build/$APP_NAME.app"

# Every build carries the app icon: stop if it isn't in the app (checked again for the disk image's copy).
require_icon() {
  local icon
  icon="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$1/Contents/Info.plist" 2>/dev/null || true)"
  [ -n "$icon" ] && [ -s "$1/Contents/Resources/${icon%.icns}.icns" ] \
    || { echo "The app icon is missing from $1" >&2; exit 1; }
}

# The app is rebuilt at the same path, often while the old one is open: tell macOS it changed,
# so Finder and the Dock show its icon instead of a cached blank one.
refresh_icon() {
  touch "$1"
  local ls=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  [ -x "$ls" ] && "$ls" -f "$1" || true
}

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN/MediaConverter" "$OUT/Contents/MacOS/MediaConverter"
cp "$BIN/mediaconvert" "$OUT/Contents/MacOS/mediaconvert"

# 7-Zip's command-line program (7zz), which opens .zip, .rar and .7z archives: the engine PeaZip uses for them.
# Free and open source (GNU LGPL, with the unRAR restriction: the RAR code may only extract). It is downloaded from
# 7-Zip's official GitHub release into a temporary folder, checked against the release's published SHA-256, built into
# the app at Contents/Helpers/7zz, and the download is deleted: the app's copy is the only one.
SEVENZIP_VERSION="26.06"
SEVENZIP_SHA256="b6f17920b4240940461dac8ef4009891881ac44d2a5ead625ede2ec8472185dd"
SEVENZIP_FILE="7z${SEVENZIP_VERSION//./}-mac.tar.xz"
SEVENZIP_DIR="$(mktemp -d)"
trap 'rm -rf "$SEVENZIP_DIR"' EXIT
curl -fsSL -o "$SEVENZIP_DIR/$SEVENZIP_FILE" "https://github.com/ip7z/7zip/releases/download/$SEVENZIP_VERSION/$SEVENZIP_FILE"
(cd "$SEVENZIP_DIR" && echo "$SEVENZIP_SHA256  $SEVENZIP_FILE" | shasum -a 256 -c --status) \
    || { echo "7-Zip download doesn't match its published SHA-256" >&2; exit 1; }
tar -xJf "$SEVENZIP_DIR/$SEVENZIP_FILE" -C "$SEVENZIP_DIR"
mkdir -p "$OUT/Contents/Helpers"
cp "$SEVENZIP_DIR/7zz" "$OUT/Contents/Helpers/7zz"
cp "$SEVENZIP_DIR/License.txt" "$OUT/Contents/Resources/7-Zip License.txt"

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
$(doc_type "Folder or archive" "Viewer" public.folder public.zip-archive com.rarlab.rar-archive org.7-zip.7-zip-archive)
  </array>
</dict>
</plist>
PLIST

codesign --force --sign - --timestamp=none "$OUT/Contents/Helpers/7zz"
codesign --force --sign - --timestamp=none "$OUT/Contents/MacOS/mediaconvert"
codesign --force --sign - --timestamp=none "$OUT"
require_icon "$OUT"
refresh_icon "$OUT"
echo "Built $OUT ($(lipo -archs "$OUT/Contents/MacOS/MediaConverter"))"

if [[ "${1:-}" == "--install" ]]; then
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$OUT" "/Applications/$APP_NAME.app"
    require_icon "/Applications/$APP_NAME.app"
    refresh_icon "/Applications/$APP_NAME.app"
    echo "Installed /Applications/$APP_NAME.app"
fi
