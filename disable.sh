#!/bin/zsh
# Turns Island off (now and at future logins). Nothing is deleted.
LABEL=local.island.notch
DOMAIN="gui/$(id -u)"
launchctl disable "$DOMAIN/$LABEL"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
echo "Island is off. Run ./enable.sh to turn it back on."
