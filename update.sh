#!/bin/zsh
# Settings → General → Updates → Auto update. Island copies this to a temporary folder and runs it as
# its own short launchd job (build.sh stops Island, which would stop anything Island itself started):
#
#   update.sh <Island folder> <owner/repo> <commit this copy was built from> <log> <job label>
#
# A git clone: GitHub's main, only on main, with no changes of your own and nothing to merge.
# A ZIP download: GitHub's ZIP of main replaces the folder, only if the folder is exactly GitHub's ZIP
# of the commit it was built from (so nothing of yours is in it); the old folder is put back if the
# build fails. Either way ./build.sh installs the new Island and restarts it. The last line in the log
# is status=ok or status=fail <why>, which Island watches for.
#
# For tests: ISLAND_UPDATE_BASE (default https://github.com) and ISLAND_UPDATE_BUILD (default ./build.sh).
folder=$1 repo=$2 built=$3 log=$4 label=$5
base=${ISLAND_UPDATE_BASE:-https://github.com}
buildcmd=${ISLAND_UPDATE_BUILD:-./build.sh}

# Cleans up first: taking the job down ends this script too.
finish() {
  echo "status=$1" >> "$log"
  [[ -n $tmp ]] && { cd /; rm -rf "$tmp"; }
  [[ -n $label ]] && launchctl bootout "gui/$(id -u)/$label" 2>/dev/null
  exit 0
}
tmp=
date >> "$log"
[[ -d $folder ]] || finish "fail no folder"

if [[ -d $folder/.git ]]; then
  cd "$folder" || finish "fail no folder"
  [[ $(git branch --show-current) == main ]] || finish "fail not on main"
  [[ -z $(git status --porcelain --untracked-files=no) ]] || finish "fail changes of your own"
  git fetch -q "$base/$repo.git" main >> "$log" 2>&1 && git merge -q --ff-only FETCH_HEAD >> "$log" 2>&1 || finish "fail download"
  $=buildcmd >> "$log" 2>&1 && finish ok || finish "fail build"
fi

# A ZIP download.
tmp=$(mktemp -d) || finish "fail temp"
cd "$tmp"
curl -fsSL --max-time 180 -o built.zip "$base/$repo/archive/$built.zip" &&
  curl -fsSL --max-time 180 -o new.zip "$base/$repo/archive/refs/heads/main.zip" &&
  unzip -q built.zip -d built && unzip -q new.zip -d new || finish "fail download"
was=(built/*(/N)) now=(new/*(/N))
(( $#was == 1 && $#now == 1 )) && [[ -x $now[1]/build.sh ]] || finish "fail download"
diff -rq -x build -x .DS_Store -x VERSION "$was[1]" "$folder" >> "$log" 2>&1 || finish "fail changes of your own"
old="$folder.island-old"
rm -rf "$old"
mv "$folder" "$old" || finish "fail move"
if ! mv "$now[1]" "$folder"; then mv "$old" "$folder"; finish "fail move"; fi
if (cd "$folder" && $=buildcmd >> "$log" 2>&1); then
  rm -rf "$old"
  finish ok
fi
rm -rf "$folder"; mv "$old" "$folder"
finish "fail build"
