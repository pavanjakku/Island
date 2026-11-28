#!/bin/zsh
# Builds Island and installs it as a background service (LaunchAgent), like NetSpeed.
set -euo pipefail
cd "$(dirname "$0")"

LABEL=local.island.notch
DEST="$HOME/Library/Application Support/Island"
APP="$DEST/Island.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

rm -rf build
mkdir -p build/Island.app/Contents/MacOS
cp Info.plist build/Island.app/Contents/Info.plist
swiftc -O -swift-version 5 main.swift -o build/Island.app/Contents/MacOS/Island
codesign --force --sign - build/Island.app

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
rm -rf "$APP"
cp -R build/Island.app "$APP"
rm -rf build

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/Island</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>LimitLoadToSessionType</key>
    <string>Aqua</string>
    <key>ProcessType</key>
    <string>Interactive</string>
</dict>
</plist>
EOF

launchctl enable "$DOMAIN/$LABEL"
launchctl bootstrap "$DOMAIN" "$PLIST"
echo "Installed and started $LABEL"
