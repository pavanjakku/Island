#!/bin/zsh
# Updates app/, the ready-made Island kept in this repository, so anyone can install it from GitHub's
# Code → Download ZIP (or get.sh) without building it. Run after committing code changes, then
# commit app/ too:
#   ./release.sh && git add app && git commit -m "app: build <hash>"
set -euo pipefail
cd "$(dirname "$0")"
git diff --quiet HEAD -- main.swift nowplaying-helper.swift brave-host.swift Info.plist \
  || { echo "Commit the code first: the ready-made app is built from committed code."; exit 1; }

NO_INSTALL=1 ./build.sh           # the same build as ./build.sh, without installing it
rm -rf app && mkdir app
cp -R build/Island.app build/island-brave-host app/
rm -rf build
cat > app/README.txt <<'TXT'
The ready-made Island, built from this repository's code by release.sh and signed on the
maintainer's Mac. install.sh in the folder above installs it; see README.md.
TXT
echo "Updated app/ (Island build $(defaults read "$PWD/app/Island.app/Contents/Info" CFBundleVersion), $(du -sh app | cut -f1))."
echo "Now: git add app && git commit -m \"app: build $(git rev-parse --short HEAD)\""
