#!/bin/sh
# Build CloudLab.app from CloudLabApp.swift. Run from anywhere.
set -e
cd "$(dirname "$0")"

APP="CloudLab.app"
swiftc -O -parse-as-library -target arm64-apple-macos14.0 \
  -framework SwiftUI -framework AppKit -framework Combine \
  CloudLabApp.swift ResourcePlan.swift ResourceAllocationSheet.swift KeyboardSupport.swift RuntimeUpgrade.swift ActivityFeed.swift ProjectLinks.swift RuntimeProviders.swift Theme.swift -o CloudLab

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp CloudLab "$APP/Contents/MacOS/CloudLab"

if [ -f AppIcon.icns ]; then
  cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Cloud Lab</string>
  <key>CFBundleDisplayName</key><string>Cloud Lab</string>
  <key>CFBundleIdentifier</key><string>local.cloudlab.app</string>
  <key>CFBundleExecutable</key><string>CloudLab</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $PWD/$APP"
