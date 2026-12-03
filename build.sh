#!/bin/bash
# Builds "Focus Guard.app" into ./dist (no Xcode needed — Command Line Tools are enough).
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP="dist/Focus Guard.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/FocusGuard "$APP/Contents/MacOS/FocusGuard"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Focus Guard</string>
  <key>CFBundleDisplayName</key><string>Focus Guard</string>
  <key>CFBundleIdentifier</key><string>local.focusguard.app</string>
  <key>CFBundleExecutable</key><string>FocusGuard</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>CFBundleURLTypes</key>
  <array><dict>
    <key>CFBundleURLName</key><string>Focus Guard actions</string>
    <key>CFBundleURLSchemes</key><array><string>focusguard</string></array>
  </dict></array>
  <key>NSAppleEventsUsageDescription</key>
  <string>Focus Guard reads the address of your current browser tab so it can block distracting sites.</string>
</dict></plist>
PLIST

codesign --force --sign - "$APP"
echo "Built $APP"
