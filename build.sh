#!/bin/zsh
# Builds Drive Manager and wraps it in an app bundle. Usage: ./build.sh [--open]
# Release CI sets VERSION, BUILD_NUMBER and SIGN_IDENTITY (a Developer ID certificate hash or name).
# Without SIGN_IDENTITY the app is signed ad hoc, which is enough to run it on this Mac.
# ARCHS picks the slices, for example ARCHS="arm64 x86_64" for the universal release build.
# Unset, it builds for this Mac only.
set -e
cd "$(dirname "$0")"
VERSION="${VERSION:-0.1}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
ARCHS="${ARCHS:-$(uname -m)}"
# One build per architecture, joined with lipo below.
slices=()
for arch in ${=ARCHS}; do
  swift build -c release --arch "$arch" -Xlinker -rpath -Xlinker @executable_path/../Frameworks
  bin_path="$(swift build -c release --arch "$arch" --show-bin-path)"
  slices+=("$bin_path/DriveManager")
done
APP="build/Drive Manager.app"
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
lipo -create "${slices[@]}" -output "$APP/Contents/MacOS/DriveManager"
mkdir -p "$APP/Contents/Resources"; cp -R Artwork "$APP/Contents/Resources/Artwork"
mv "$APP/Contents/Resources/Artwork/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
mkdir -p "$APP/Contents/Frameworks"
SPARKLE=".build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
ditto "$SPARKLE" "$APP/Contents/Frameworks/Sparkle.framework"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Drive Manager</string>
<key>CFBundleIdentifier</key><string>com.joemattiello.DriveManager</string>
<key>CFBundleExecutable</key><string>DriveManager</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>SUFeedURL</key><string>https://github.com/JoeMatt/DriveManager/releases/latest/download/appcast.xml</string>
<key>SUPublicEDKey</key><string>xaNwa8oH5KmElpr3mlizhQy1BdfN0oInmze7XNQQhyw=</string>
<key>SUVerifyUpdateBeforeExtraction</key><true/>
<key>SURequireSignedFeed</key><true/>
<key>SUEnableAutomaticChecks</key><true/>
<key>SUAutomaticallyUpdate</key><false/>
<key>NSBonjourServices</key><array><string>_drivelink._tcp</string><string>_smb._tcp</string><string>_afpovertcp._tcp</string><string>_nfs._tcp</string></array>
<key>NSAppleEventsUsageDescription</key><string>Drive Manager asks Finder to redraw the startup volume after updating its live icon.</string>
<key>NSLocalNetworkUsageDescription</key><string>Drive Manager finds other Macs you have paired, to show and manage their drives, and file servers whose shares it can mount.</string>
</dict></plist>
P
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
else
  sparkle="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
  sign=(codesign --force --sign "$SIGN_IDENTITY" --timestamp --options runtime)
  "${sign[@]}" "$sparkle/Autoupdate"
  "${sign[@]}" "$sparkle/Updater.app"
  for service in "$sparkle"/XPCServices/*.xpc(N); do
    "${sign[@]}" "$service"
  done
  "${sign[@]}" "$sparkle"
  "${sign[@]}" --entitlements DriveManager.entitlements "$APP"
fi
echo "Built $APP"
[[ "$1" == "--open" ]] && open "$APP" || true
