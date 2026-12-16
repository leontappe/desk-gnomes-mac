#!/bin/bash
# Builds "build/Desk Gnomes.app" (universal) and a zip for releases.
# usage: scripts/build-app.sh [version]
#
# Signing (optional):
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"  sign with hardened runtime
#   NOTARY_PROFILE=desk-gnomes                                also notarize and staple; create the
#       profile once with: xcrun notarytool store-credentials desk-gnomes --apple-id ... --team-id ...
# Without SIGN_IDENTITY the app is ad-hoc signed and users must allow it once in
# System Settings > Privacy & Security.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-0.0.0}"
APP="build/Desk Gnomes.app"
ARCHS=(--arch arm64 --arch x86_64)

swift build -c release "${ARCHS[@]}"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/DeskGnomes"

rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/DeskGnomes"

swift scripts/make-icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
rm -rf build/AppIcon.iconset

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Desk Gnomes</string>
    <key>CFBundleDisplayName</key><string>Desk Gnomes</string>
    <key>CFBundleIdentifier</key><string>de.mittwald.desk-gnomes</string>
    <key>CFBundleExecutable</key><string>DeskGnomes</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>LSMultipleInstancesProhibited</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

ZIP="build/DeskGnomes-${VERSION}.zip"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
    codesign --verify --strict --verbose=2 "$APP"
    if [[ -n "${NOTARY_PROFILE:-}" ]]; then
        ditto -c -k --keepParent "$APP" "$ZIP"
        xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$APP"
        rm "$ZIP"
        spctl --assess --type execute --verbose=2 "$APP"
    fi
else
    codesign --force --sign - "$APP"
fi
ditto -c -k --keepParent "$APP" "$ZIP"
echo "built $APP and $ZIP"
