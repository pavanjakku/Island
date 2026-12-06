#!/bin/zsh
# Builds Island and installs it as a background service (LaunchAgent), like NetSpeed.
set -euo pipefail
cd "$(dirname "$0")"

LABEL=local.island.notch
DEST="$HOME/Library/Application Support/Island.noindex"   # .noindex: Spotlight skips it
APP="$DEST/Island.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

rm -rf build
mkdir -p build/Island.app/Contents/MacOS
cp Info.plist build/Island.app/Contents/Info.plist
mkdir -p build/Island.app/Contents/Resources
cp AppIcon.icns build/Island.app/Contents/Resources/AppIcon.icns
# One app for every Mac: built for Apple chips and Intel, joined into a universal binary.
# MIN must match LSMinimumSystemVersion in Info.plist.
MIN=26.0
swiftc -O -swift-version 5 -target arm64-apple-macos$MIN main.swift -o build/Island-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos$MIN main.swift -o build/Island-x86_64
lipo -create build/Island-arm64 build/Island-x86_64 -output build/Island.app/Contents/MacOS/Island
rm -f build/Island-arm64 build/Island-x86_64
# Sign with the fixed "Claude Projects Code Signing" certificate (in the login keychain) so the
# identity stays the same across rebuilds and macOS keeps permissions. Falls back to ad-hoc.
IDENTITY="Claude Projects Code Signing"
if security find-identity -p codesigning | grep -q "$IDENTITY"; then
    codesign --force --sign "$IDENTITY" build/Island.app
else
    codesign --force --sign - build/Island.app
fi

# The old System Settings page (replaced by Island's own settings window): remove it if installed.
rm -rf "$HOME/Library/PreferencePanes/Island.prefPane"

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
rm -rf "$HOME/Library/Application Support/Island/Island.app"   # old location (was indexed by Spotlight)
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
rm -rf "$APP"
cp -R build/Island.app "$APP"
cp island "$DEST/island"   # the island command for Shortcuts/Terminal
cp claude-hook "$DEST/claude-hook"   # Claude Code hooks call this (see README)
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
    <true/>
    <key>ThrottleInterval</key>
    <integer>30</integer>      <!-- if it ever crashes at launch, retry every 30 s, not every 10 -->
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
