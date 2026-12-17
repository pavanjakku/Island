#!/bin/zsh
# Downloads Island from GitHub and installs it:
#
#   curl -fsSL https://raw.githubusercontent.com/pavanjakku/Island/main/get.sh | zsh
#
# What it does, all as you (no admin password): downloads this repository as a ZIP (the same as
# Code → Download ZIP on GitHub), unzips it in a temporary folder, and runs its install.sh, which
# copies the ready-made app to ~/Library/Application Support/Island.noindex/ and starts it at login.
set -euo pipefail
URL="https://github.com/pavanjakku/Island/archive/refs/heads/main.zip"
TMP=$(mktemp -d -t island-get)
trap 'rm -rf "$TMP"' EXIT
echo "Downloading Island…"
curl -fsSL "$URL" -o "$TMP/Island.zip" || { echo "Couldn't download $URL"; exit 1; }
ditto -x -k "$TMP/Island.zip" "$TMP"
zsh "$TMP/Island-main/install.sh"
echo "Island is installed. Look at the top centre of your screen."
