#!/bin/bash
# Builds MacDirStat.app into ./build using swiftc directly (no Xcode or SwiftPM required).
#   scripts/build.sh            # release build
#   scripts/build.sh debug      # debug build
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
APP="build/MacDirStat.app"
ARCH="$(uname -m)"
OPT=(-O)
[[ "$CONFIG" == "debug" ]] && OPT=(-Onone -g)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

python3 scripts/create-icon.py
iconutil -c icns build/MacDirStat.iconset -o "$APP/Contents/Resources/MacDirStat.icns"

swiftc "${OPT[@]}" \
    -swift-version 5 \
    -target "$ARCH-apple-macos14.0" \
    -sdk "$(xcrun --show-sdk-path)" \
    -parse-as-library \
    -module-name MacDirStat \
    -o "$APP/Contents/MacOS/MacDirStat" \
    Sources/MacDirStat/*.swift

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>MacDirStat</string>
    <key>CFBundleIdentifier</key><string>com.macdirstat.MacDirStat</string>
    <key>CFBundleName</key><string>MacDirStat</string>
    <key>CFBundleDisplayName</key><string>MacDirStat</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>CFBundleIconFile</key><string>MacDirStat.icns</string>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "warning: ad-hoc codesign failed"
echo "Built $APP"
