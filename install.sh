#!/bin/zsh
# Installs Island: copies it to ~/Library/Application Support/Island.noindex/ and starts it now and at
# every login. No admin password.
#   zsh install.sh             from this repository (GitHub's Download ZIP, or a clone): the
#                              ready-made app in app/ (made by release.sh)
#   ./install.sh build         what ./build.sh just built
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
if [[ -n ${1:-} ]]; then
  FROM=$1; HELPERS=$1                      # a build folder: everything side by side
else
  FROM=$HERE/app; HELPERS=$HERE            # the repository: the app in app/, the small scripts beside install.sh
fi
[[ -d "$FROM/Island.app" ]] || { echo "No Island.app in $FROM (building it yourself? run ./build.sh)"; exit 1; }
MAJOR=$(sw_vers -productVersion | cut -d. -f1)
(( MAJOR >= 26 )) || { echo "Island needs macOS 26 Tahoe or later (this Mac has $(sw_vers -productVersion))."; exit 1; }

LABEL=local.island.notch
DEST="$HOME/Library/Application Support/Island.noindex"   # .noindex: Spotlight skips it
APP="$DEST/Island.app"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
mkdir -p "$DEST" "$HOME/Library/LaunchAgents"
rm -rf "$APP"
cp -R "$FROM/Island.app" "$APP"
cp "$HELPERS/island" "$DEST/island"   # the island command for Shortcuts/Terminal
cp "$HELPERS/claude-hook" "$DEST/claude-hook"   # Claude Code hooks call this (see README)
cp "$HELPERS/uninstall.sh" "$DEST/uninstall.sh"   # removing it later: zsh …/Island.noindex/uninstall.sh
cp "$FROM/island-brave-host" "$DEST/island-brave-host"
chmod +x "$APP/Contents/MacOS/Island" "$DEST/island" "$DEST/claude-hook" "$DEST/uninstall.sh" "$DEST/island-brave-host"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true   # a downloaded copy: macOS would refuse to start it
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
