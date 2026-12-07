#!/bin/zsh
# Builds Drive Manager and wraps it in an app bundle. Usage: ./build.sh [--open]
# Release CI sets VERSION, BUILD_NUMBER and SIGN_IDENTITY (a Developer ID certificate hash or name).
# Without SIGN_IDENTITY the app is signed ad hoc, which is enough to run it on this Mac.
set -e
cd "$(dirname "$0")"
VERSION="${VERSION:-0.1}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
swift build -c release
APP="build/Drive Manager.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp .build/release/DriveManager "$APP/Contents/MacOS/DriveManager"
mkdir -p "$APP/Contents/Resources"; cp -R Artwork "$APP/Contents/Resources/Artwork"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Drive Manager</string>
<key>CFBundleIdentifier</key><string>com.joemattiello.DriveManager</string>
<key>CFBundleExecutable</key><string>DriveManager</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSBonjourServices</key><array><string>_drivelink._tcp</string></array>
<key>NSLocalNetworkUsageDescription</key><string>Drive Manager finds other Macs you have paired so it can show and manage their drives.</string>
</dict></plist>
P
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
else
  codesign --force --sign "$SIGN_IDENTITY" --timestamp --options runtime "$APP"
fi
echo "Built $APP"
[[ "$1" == "--open" ]] && open "$APP" || true
