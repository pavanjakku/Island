#!/bin/zsh
# Turns Island on (now and at every login).
LABEL=local.island.notch
DOMAIN="gui/$(id -u)"
launchctl enable "$DOMAIN/$LABEL"
launchctl bootstrap "$DOMAIN" "$HOME/Library/LaunchAgents/$LABEL.plist" 2>/dev/null || true
launchctl kickstart "$DOMAIN/$LABEL"
echo "Island is on."
