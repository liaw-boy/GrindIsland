#!/bin/sh
# Builds GrindIsland.app from source (Apple silicon only): release binary + Support/Info.plist + Sparkle.framework,
# signed with the "GrindIsland Release Signing" identity from the login keychain, or ad-hoc when it is missing.
# A stable identity keeps macOS permissions (Calendar, Reminders, Automation) across updates.
# Usage: scripts/build-app.sh [output path, default GrindIsland.app]   (SIGN_ID=... to use another identity)
set -eu
cd "$(dirname "$0")/.."
APP=${1:-GrindIsland.app}
SPARKLE=.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework

IDENTITY=${SIGN_ID:-GrindIsland Release Signing}
security find-identity -p codesigning | grep -q "\"$IDENTITY\"" || { echo "no \"$IDENTITY\" identity: ad-hoc signing"; IDENTITY=-; }

swift build -c release
BIN=$(swift build -c release --show-bin-path)
TMP="$APP.tmp"
rm -rf "$TMP"
mkdir -p "$TMP/Contents/MacOS" "$TMP/Contents/Frameworks"
cp "$BIN/GrindIsland" "$TMP/Contents/MacOS/"
# Drop debug and local symbols: they carry the build machine's absolute source paths (user name, folders).
strip -S -x "$TMP/Contents/MacOS/GrindIsland"
cp Support/Info.plist "$TMP/Contents/"
mkdir -p "$TMP/Contents/Resources"
cp Support/AppIcon.icns "$TMP/Contents/Resources/"   # drawn by scripts/make-icon.swift
cp -R Support/en.lproj Support/zh-Hant.lproj "$TMP/Contents/Resources/"
cp -R Support/zh-Hant.lproj "$TMP/Contents/Resources/zh-Hans.lproj"   # Simplified Chinese systems get Chinese, not English
ditto "$SPARKLE" "$TMP/Contents/Frameworks/Sparkle.framework"
# Hardened runtime: no injected libraries (DYLD_INSERT_LIBRARIES) can borrow the app's permissions.
# Sparkle first (its own helpers, no app entitlements), then the app with only what it uses.
codesign --force --deep --options runtime --sign "$IDENTITY" "$TMP/Contents/Frameworks/Sparkle.framework"
codesign --force --options runtime --entitlements Support/GrindIsland.entitlements --sign "$IDENTITY" "$TMP"
codesign --verify --deep --strict "$TMP"
rm -rf "$APP"
mv "$TMP" "$APP"
echo "built $APP"
