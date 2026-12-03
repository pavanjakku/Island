#!/bin/zsh
# Removes Island completely.
LABEL=local.island.notch
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl enable "gui/$(id -u)/$LABEL" 2>/dev/null || true   # clear any saved "disabled" flag
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/PreferencePanes/Island.prefPane"   # its page in System Settings
rm -rf "$HOME/Library/Application Support/Island" "$HOME/Library/Application Support/Island.noindex"
defaults delete "$LABEL" 2>/dev/null || true
echo "Removed Island."
