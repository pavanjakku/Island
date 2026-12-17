#!/bin/zsh
# Builds Island from main.swift and installs it as a background service (LaunchAgent), like NetSpeed.
# (A downloaded copy is installed by install.sh alone; ./release.sh makes that download.)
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
  git diff --quiet HEAD -- main.swift nowplaying-helper.swift 2>/dev/null || BUILD="$BUILD-changes"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" build/Island.app/Contents/Info.plist
fi
mkdir -p build/Island.app/Contents/Resources
cp AppIcon.icns build/Island.app/Contents/Resources/AppIcon.icns
# One app for every Mac: built for Apple chips and Intel, joined into a universal binary.
# MIN must match LSMinimumSystemVersion in Info.plist.
MIN=26.0
swiftc -O -swift-version 5 -target arm64-apple-macos$MIN main.swift -o build/Island-arm64
swiftc -O -swift-version 5 -target x86_64-apple-macos$MIN main.swift -o build/Island-x86_64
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

cp island claude-hook uninstall.sh build/
# NO_INSTALL=1 ./build.sh: built in build/ only (./release.sh packs it). Otherwise installed, with the
# same steps a downloaded copy uses: see install.sh.
if [[ -n ${NO_INSTALL:-} ]]; then echo "Built in build/ (not installed)"; exit 0; fi
./install.sh build
rm -rf build
