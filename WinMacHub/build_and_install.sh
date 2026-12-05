#!/bin/zsh
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/WinMacHub.app"
PLIST="$HOME/Library/LaunchAgents/com.local.winmachub.plist"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

/usr/bin/swiftc -O -swift-version 5 \
  -framework AppKit \
  -framework WebKit \
  -framework CryptoKit \
  -framework CoreImage \
  "$DIR/Sources/WinMacHub.swift" \
  -o "$APP/Contents/MacOS/WinMacHub"

cp "$DIR/Resources/ui.html" "$APP/Contents/Resources/ui.html"
if [ -f "$DIR/Resources/AppIcon.icns" ]; then
  cp "$DIR/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

cat <<'PLISTEOF' > "$APP/Contents/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleExecutable</key>
  <string>WinMacHub</string>
  <key>CFBundleIdentifier</key>
  <string>com.local.winmachub</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>WinMacHub</string>
  <key>CFBundleDisplayName</key>
  <string>WinMac Hub</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
    <key>NSAllowsLocalNetworking</key>
    <true/>
  </dict>
</dict>
</plist>
PLISTEOF

xattr -cr "$APP"
touch "$APP"

cat <<AGENTEOF > "$PLIST"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.local.winmachub</string>
  <key>ProgramArguments</key>
  <array>
    <string>/Applications/WinMacHub.app/Contents/MacOS/WinMacHub</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
</dict>
</plist>
AGENTEOF

pkill -x WinMacHub 2>/dev/null || true
sleep 0.5
launchctl bootout "gui/$(id -u)" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
open -a "$APP"
echo "BUILD_AND_INSTALL_OK"
