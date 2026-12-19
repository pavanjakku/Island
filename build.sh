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
# The build's commit, so a problem report names the exact code ("a1b2c3d", "-changes" if not committed).
if BUILD=$(git rev-parse --short HEAD 2>/dev/null); then
  git diff --quiet HEAD -- Sources nowplaying-helper.swift 2>/dev/null || BUILD="$BUILD-changes"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" build/Island.app/Contents/Info.plist
elif [[ $(head -1 VERSION 2>/dev/null) =~ '^[0-9a-f]{7,40}$' ]]; then
  # Downloaded as a ZIP from GitHub: GitHub writes the commit into VERSION (see .gitattributes).
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(head -1 VERSION)" build/Island.app/Contents/Info.plist
fi
# Where this project is, for Settings → Run tests (it runs tests/check.sh from here).
/usr/libexec/PlistBuddy -c "Add :IslandProjectFolder string $PWD" build/Island.app/Contents/Info.plist || true
mkdir -p build/Island.app/Contents/Resources
cp AppIcon.icns build/Island.app/Contents/Resources/AppIcon.icns
# One app for every Mac: built for Apple chips and Intel, joined into a universal binary.
# MIN must match LSMinimumSystemVersion in Info.plist.
MIN=26.0
# -wmo: the files in Sources optimised as one, as the single main.swift was (and builds as fast).
swiftc -O -wmo -swift-version 5 -target arm64-apple-macos$MIN Sources/*.swift -o build/Island-arm64
swiftc -O -wmo -swift-version 5 -target x86_64-apple-macos$MIN Sources/*.swift -o build/Island-x86_64
lipo -create build/Island-arm64 build/Island-x86_64 -output build/Island.app/Contents/MacOS/Island
rm -f build/Island-arm64 build/Island-x86_64
# The link Brave starts for the "Island for YouTube Music" extension (see brave-extension/).
swiftc -O -swift-version 5 -target arm64-apple-macos$MIN brave-host.swift -o build/host-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos$MIN brave-host.swift -o build/host-x86_64
lipo -create build/host-arm64 build/host-x86_64 -output build/island-brave-host
rm -f build/host-arm64 build/host-x86_64
# The Now Playing reader for music apps Island doesn't know by name: a small library Apple's perl
# loads (see nowplaying-helper.swift), kept inside the app.
swiftc -O -swift-version 5 -emit-library -target arm64-apple-macos$MIN nowplaying-helper.swift -o build/np-arm64.dylib
swiftc -O -swift-version 5 -emit-library -target x86_64-apple-macos$MIN nowplaying-helper.swift -o build/np-x86_64.dylib
lipo -create build/np-arm64.dylib build/np-x86_64.dylib -output build/Island.app/Contents/Resources/libisland-nowplaying.dylib
rm -f build/np-arm64.dylib build/np-x86_64.dylib
# Sign with the "Claude Projects Code Signing" certificate, made on the first build if this Mac
# doesn't have it yet (macOS asks once for your login password); see signing.sh.
source ./signing.sh
sign_app build/Island.app/Contents/Resources/libisland-nowplaying.dylib
sign_app build/Island.app
sign_app build/island-brave-host

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
rm -rf "$APP"
cp -R build/Island.app "$APP"
cp island "$DEST/island"   # the island command for Shortcuts/Terminal
cp claude-hook "$DEST/claude-hook"   # Claude Code hooks call this (see README)
cp build/island-brave-host "$DEST/island-brave-host"
# Tell Brave where that link is, and that only the Island for YouTube Music extension may start it
# (only if Brave has been used on this Mac). Brave 1.85 on macOS looks in Google Chrome's folder for
# these files, older Brave versions in its own folder, so the file goes in both.
if [[ -d "$HOME/Library/Application Support/BraveSoftware/Brave-Browser" ]]; then
for hosts in "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts" \
             "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"; do
mkdir -p "$hosts"
cat > "$hosts/local.island.ytmusic.json" <<HOST
{
  "name": "local.island.ytmusic",
  "description": "Island for YouTube Music",
  "path": "$DEST/island-brave-host",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://pkanaccebgnbikelfonphfdbabmnkfci/"]
}
HOST
done
fi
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
