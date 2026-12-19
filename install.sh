#!/bin/zsh
# Island in one line (it builds on your Mac; nothing ready-made is downloaded):
#
#   curl -fsSL https://raw.githubusercontent.com/pavanjakku/Island/main/install.sh | zsh
#
# Downloads this project as a ZIP from GitHub into ~/Island (or $ISLAND_DIR), then runs ./build.sh
# there, which builds Island and starts it. Auto update (Settings → General → Updates) can keep that
# folder current. To remove Island later: ~/Island/uninstall.sh
# All in one block: read in full before anything runs, so nothing it starts can eat the rest of a piped script.
{
dest=${ISLAND_DIR:-$HOME/Island}
repo=pavanjakku/Island

say() { print -r -- $'\e[1m'"$1"$'\e[0m'; }      # bold; -r: a folder name with % or \ prints as it is

# macOS 26 or newer.
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 26 )) || { say "Island needs macOS 26 or newer (this Mac has $(sw_vers -productVersion))."; exit 1; }

# Apple's Command Line Tools, to build it.
if ! xcode-select -p >/dev/null 2>&1; then
  xcode-select --install 2>/dev/null
  say "Island needs Apple's free Command Line Tools to build. Install them in the window that just opened, then run this command again."
  exit 1
fi

# Already there: Island's own updates take it from here.
if [[ -e $dest ]]; then
  if [[ -x $dest/build.sh && ( -f $dest/Sources/main.swift || -f $dest/main.swift ) ]]; then
    say "Island is already in $dest."
    print -r -- "To build it again: cd ${(q)dest} && ./build.sh"
    print -r -- "To get the newest version: Island Settings → General → Updates."
  else
    say "$dest already exists and isn't Island. Choose another folder, e.g.:"
    print -r -- "  curl -fsSL https://raw.githubusercontent.com/$repo/main/install.sh | ISLAND_DIR=~/Projects/Island zsh"
  fi
  exit 1
fi

tmp=$(mktemp -d) || exit 1
trap 'cd /; rm -rf "$tmp"' EXIT
say "Downloading Island…"
curl -fsSL --max-time 180 -o "$tmp/island.zip" "https://github.com/$repo/archive/refs/heads/main.zip" &&
  unzip -q "$tmp/island.zip" -d "$tmp/x" || { say "Couldn't download Island. Check your connection and try again."; exit 1; }
src=("$tmp"/x/*(/N))
[[ $#src == 1 && -x $src[1]/build.sh ]] || { say "The download looks wrong. Try again in a minute."; exit 1; }
mkdir -p "${dest:h}" && mv "$src[1]" "$dest" || { say "Couldn't create $dest."; exit 1; }

say "Building Island (about a minute)…"
cd "$dest" && ./build.sh </dev/null || { say "The build didn't finish. The project is in $dest; run ./build.sh there to try again."; exit 1; }

say "Island is installed and running: look at the top centre of your screen."
print -r -- "Play a song in Spotify or Music and say Allow when macOS asks."
print -r -- "Settings: the ⚙︎ in the open island. Project folder: $dest"
}
