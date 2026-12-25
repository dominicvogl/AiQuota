#!/bin/bash
# Builds AiQuota.app into ./build.
#
#   scripts/build-app.sh            build only
#   scripts/build-app.sh install    build, copy to /Applications and start it
set -euo pipefail

cd "$(dirname "$0")/.."

APP_NAME="AiQuota"
BUNDLE_ID="local.aiquota.AiQuota"
VERSION="1.0.0"
APP="build/$APP_NAME.app"

echo "→ Compiling (release)"
swift build -c release
BINARY="$(swift build -c release --show-bin-path)/$APP_NAME"

echo "→ Assembling $APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp -f "$BINARY" "$APP/Contents/MacOS/$APP_NAME"

ICONSET="build/AppIcon.iconset"
"$BINARY" --appicon "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleDevelopmentRegion</key><string>de</string>
    <key>CFBundleLocalizations</key><array><string>de</string><string>en</string></array>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <!-- Menu bar only: no Dock icon. -->
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "→ Signing (ad hoc, for this Mac only)"
codesign --force --sign - "$APP"

echo "✓ Built $APP"

if [[ "${1:-}" == "install" ]]; then
    DEST="/Applications/$APP_NAME.app"
    echo "→ Installing to $DEST"
    pkill -x "$APP_NAME" 2>/dev/null || true
    ditto "$APP" "$DEST"
    open "$DEST"
    echo "✓ Installed and started"
fi
