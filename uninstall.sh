#!/bin/zsh
# Removes Island completely.
LABEL=local.island.notch
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl enable "gui/$(id -u)/$LABEL" 2>/dev/null || true   # clear any saved "disabled" flag
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/PreferencePanes/Island.prefPane"   # its page in System Settings
rm -rf "$HOME/Library/Application Support/Island" "$HOME/Library/Application Support/Island.noindex"
defaults delete "$LABEL" 2>/dev/null || true
rm -f "$HOME/Library/Application Support/BraveSoftware/Brave-Browser/NativeMessagingHosts/local.island.ytmusic.json" \
      "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/local.island.ytmusic.json"   # Brave link
echo "Removed Island."
