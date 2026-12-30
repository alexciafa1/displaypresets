#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
APP="$PWD/build.noindex/Display Presets.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [[ -n "${MACOS_SDK_PATH:-}" ]]; then
    SDK="$MACOS_SDK_PATH"
elif [[ -d /Library/Developer/CommandLineTools/SDKs/MacOSX15.2.sdk ]]; then
    SDK=/Library/Developer/CommandLineTools/SDKs/MacOSX15.2.sdk
else
    SDK="$(xcrun --sdk macosx --show-sdk-path)"
fi
echo "Building with SDK: $SDK"
xcrun swiftc -sdk "$SDK" -swift-version 5 -O -target arm64-apple-macos14.0 Sources/DisplayPresets.swift -o "$APP/Contents/MacOS/Display Presets"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>it</string>
<key>CFBundleLocalizations</key><array><string>it</string><string>en</string></array>
<key>CFBundleName</key><string>Display Presets</string>
<key>CFBundleDisplayName</key><string>Display Presets</string>
<key>CFBundleIdentifier</key><string>it.ciafardini.displaypresets</string>
<key>CFBundleVersion</key><string>16</string>
<key>CFBundleShortVersionString</key><string>0.5.2</string>
<key>CFBundleExecutable</key><string>Display Presets</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
if [ -f AppIcon.icns ]; then cp AppIcon.icns "$APP/Contents/Resources/"; fi
/usr/bin/ditto Resources "$APP/Contents/Resources"
plutil -lint "$APP/Contents/Resources/en.lproj/Localizable.strings" "$APP/Contents/Resources/it.lproj/Localizable.strings"
codesign --force --sign - "$APP"
"$APP/Contents/MacOS/Display Presets" --self-test
