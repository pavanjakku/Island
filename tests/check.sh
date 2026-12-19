#!/bin/zsh
# Island's automatic test run: checks the installed Island through its test hooks (./test.sh) and
# prints PASS / FAIL / SKIP for each check, then a total. Run it after ./build.sh, before committing:
#
#   tests/check.sh            everything (about 3 minutes)
#   tests/check.sh quick      without the screen recordings (about 1 minute)
#
# It never clicks or types into other apps, never touches the clipboard, and puts back every setting
# it changes. Checks that need music playing (Spotify or Music) are skipped when nothing plays.
setopt nounset pipefail
cd "$(dirname "$0")/.."
# One run at a time: two would each put back the settings the other had changed.
LOCK=${TMPDIR:-/tmp}/island-check.lock
find "$LOCK" -maxdepth 0 -mmin +10 -exec rmdir {} \; 2>/dev/null   # left by a run that was killed
mkdir "$LOCK" 2>/dev/null || { echo "Island's tests are already running (another window). Wait for it to finish."; exit 1; }
ROOT=$PWD
QUICK=${1:-}
STATUS="$HOME/Library/Application Support/Island.noindex/status.txt"
WORK=$(mktemp -d -t island-check)
trap 'rm -rf "$WORK"; rmdir "$LOCK" 2>/dev/null' EXIT
pass=0; fail=0; skip=0; failed=()

ok()   { print -P "%F{green}PASS%f  $1"; pass=$((pass+1)); }
bad()  { print -P "%F{red}FAIL%f  $1${2:+  ($2)}"; fail=$((fail+1)); failed+=("$1"); }
none() { print -P "%F{yellow}SKIP%f  $1${2:+  ($2)}"; skip=$((skip+1)); }
hook() { ./test.sh "$1" >/dev/null 2>&1; }
# The status line's value for a key (e.g. field state → "compact").
field() { hook status; sleep 0.6; tr ' ' '\n' < "$STATUS" | grep -m1 "^$1=" | cut -d= -f2-; }
islandpid() { pgrep -f "Island.app/Contents/MacOS/Island" | head -1; }

# Settings this run changes, put back as they were at the end (also after Ctrl-C).
SAVED=()
remember() {   # remember <key>: its value now ("" = never set, so the default)
  local k=$1 v
  v=$(defaults read local.island.notch "$k" 2>/dev/null || true)
  SAVED+=("$k=$v")
}
# Switches that start off when never set (every other switch starts on).
OFF_BY_DEFAULT=(hideWhenMirrored alertsOnLockScreen chargerWatts lighterBars alertUpdate autoUpdate clipCopyText selfCheck)
restore() {
  local unset=()
  for kv in "${SAVED[@]}"; do
    local k=${kv%%=*} v=${kv#*=}
    if [[ -z $v ]]; then   # never set: Island back on its default, then the key removed again
      (( ${OFF_BY_DEFAULT[(Ie)$k]} )) && hook "setting:$k=0" || hook "setting:$k=1"
      unset+=($k)
    else hook "setting:$k=$v"; fi
  done
  sleep 1                  # Island saves each change a moment later: only then is the key removed
  for k in $unset; do defaults delete local.island.notch "$k" 2>/dev/null || true; done
  hook capture:off; hook lock:off; hook mirror:off; hook reset
}
trap 'restore; rm -rf "$WORK"; rmdir "$LOCK" 2>/dev/null' EXIT INT TERM
for k in showMusic pauseOnDisconnect pauseForOtherAudio hideWhenMirrored alertsOnLockScreen showDownloads \
         chargerWatts alertPower alertHot alertsAll; do remember $k; done

print "Island check — $(date '+%Y-%m-%d %H:%M')"

# 1. The code builds without warnings (type check only: nothing installed by this step).
if out=$(swiftc -swift-version 5 -target arm64-apple-macos26.0 -typecheck Sources/*.swift 2>&1); then
  n=$(print -r -- "$out" | grep -c "warning:" || true)
  [[ $n == 0 ]] && ok "compiles with no warnings" || bad "compiles with no warnings" "$n warnings"
else bad "compiles" "errors"; fi

# 1b. The small fixed rules (names, links, secrets, limits): tests/rules.sh.
if out=$(tests/rules.sh 2>&1); then ok "rules: $(print -r -- "$out" | tail -1)"
else bad "rules" "$(print -r -- "$out" | grep -m3 FAIL | tr '\n' ' ')"; fi

# 2. Island is running and has what it needs.
PID=$(islandpid)
[[ -n $PID ]] && ok "Island is running" || { bad "Island is running"; print "Not running: run ./build.sh first."; exit 1; }
CRASHES_BEFORE=$(ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -c "^Island" || true)
[[ $(field ax) == true ]] && ok "Accessibility on" || none "Accessibility on" "off: key features can't be checked"
[[ $(field hotkey) == 0 ]] && ok "clipboard shortcut registered" || bad "clipboard shortcut registered"

# 3. Every alert preview shows its alert.
typeset -A previews=(
  alertPower "Charging" chargerWatts "Charging" alertLowBattery "Battery" alertHeadphones "Connected"
  alertScreens "iPad" alertDrives "T7" alertNetwork "Online" alertStorage "Storage" alertHot "Throttling"
  alertAccessibility "Accessibility" alertApps "Installed" alertClaude "Claude" alertUpdate "Island")
for k in ${(k)previews}; do
  hook reset; sleep 0.3
  hook "setting:preview=$k"; sleep 0.9
  n=$(field notice)
  [[ ${n%%|*} == ${previews[$k]} ]] && ok "preview: $k" || bad "preview: $k" "showed '$n'"
done
hook "setting:preview=chargerWatts"; sleep 0.9
[[ $(field notice) == *_W ]] && ok "preview: charger power shows watts" || bad "preview: charger power shows watts"
hook reset; sleep 4

# 4. Locked: hidden, and back after unlocking.
hook lock:on; sleep 1.2
a=$(field alpha); hook lock:off; sleep 1.2; b=$(field alpha)
[[ $a == 0.00 && $b == 1.00 ]] && ok "hidden while locked, back after" || bad "hidden while locked, back after" "alpha $a → $b"

# 5. Alerts on the lock screen: battery shows, other alerts don't; switch off: nothing shows.
hook setting:alertsOnLockScreen=1; hook lock:on; sleep 1.2
hook charging; sleep 0.8; a=$(field alpha)
hook drivemount; sleep 0.8; b=$(field alpha)
hook setting:alertsOnLockScreen=0; sleep 4; hook charging; sleep 0.8; c=$(field alpha)
hook lock:off; sleep 1.2
[[ $a != 0.00 && $b == 0.00 && $c == 0.00 ]] && ok "lock screen alerts: only battery/network, only when on" \
  || bad "lock screen alerts" "charging $a, drive $b, switch off $c"

# 6. Hide while mirrored.
hook setting:hideWhenMirrored=1; hook mirror:on; sleep 1.2; a=$(field alpha)
hook mirror:off; sleep 1.2; b=$(field alpha)
hook setting:hideWhenMirrored=0; hook mirror:on; sleep 1.2; c=$(field alpha); hook mirror:off; sleep 1
[[ $a == 0.00 && $b == 1.00 && $c == 1.00 ]] && ok "hide while mirrored (and only when switched on)" \
  || bad "hide while mirrored" "on $a, after $b, switch off $c"

# 7. A switched-off feature stops its background work (Downloads: its folder isn't watched).
hook setting:showDownloads=1; sleep 1.5
a=$(lsof -p "$(islandpid)" 2>/dev/null | grep -c "/Downloads" || true)
hook setting:showDownloads=0; sleep 1.5
b=$(lsof -p "$(islandpid)" 2>/dev/null | grep -c "/Downloads" || true)
[[ $a -gt 0 && $b == 0 ]] && ok "switched off: Downloads folder not watched" || bad "switched off stops work" "watching $a → $b"

# 8. Mac running hot: the alert only while its switch is on.
hook setting:alertHot=0; hook hot; sleep 1; a=$(field notice)
hook hot:none; hook setting:alertHot=1; sleep 4.5
[[ ${a%%|*} != Throttling ]] && ok "switched off: no overheating alert" || bad "switched off: no overheating alert"
hook reset; sleep 1

# 9. Pause features work with Show music off (needs music playing).
if [[ -n $(field pos) ]]; then
  hook setting:showMusic=0; sleep 2.5; a=$(field pos); s1=$(field state)
  hook setting:pauseOnDisconnect=0; hook setting:pauseForOtherAudio=0; sleep 2.5; b=$(field pos)
  hook setting:pauseOnDisconnect=1; hook setting:pauseForOtherAudio=1; hook setting:showMusic=1; sleep 2.5; c=$(field pos)
  [[ -n $a && -z $b && -n $c ]] && ok "song read for pausing with Show music off, not when all off" \
    || bad "pause features with Show music off" "'$a' '$b' '$c'"
  [[ $s1 != compact ]] && ok "Show music off: island shows no song" || bad "Show music off: island shows no song" "state $s1"
else none "pause features with Show music off" "no music playing"; fi

# 10. Settings: every page opens.
hook settings; sleep 1.2
for i in 0 1 2 3 4 5 6; do hook "settings:page:$i"; sleep 0.6; done
hook settings:close; sleep 0.5
[[ $(islandpid) == $PID ]] && ok "every Settings page opens" || bad "every Settings page opens" "Island restarted"

# 11. Alert → music: the song shows as the alert closes, no empty island (screen recording).
if [[ $QUICK == quick ]]; then none "alert to music is smooth" "quick run"
else
  # Nothing playing: Island's sample song (shown only, nothing plays; gone again after the check).
  sample=; [[ -z $(field pos) || $(field state) != compact ]] && { sample=1; hook samplemusic:playing; sleep 1.5; }
  swiftc -O -swift-version 5 tests/tools/frames.swift -o "$WORK/frames" 2>/dev/null
  hook capture:on; hook drivemount; sleep 2.2
  screencapture -v -V 3 -R 400,0,700,50 "$WORK/t.mov" 2>/dev/null; hook capture:off
  [[ -n $sample ]] && hook nomusic
  gap=$("$WORK/frames" "$WORK/t.mov" | awk '{split($3,a,"="); l=a[2]; if(!s && l<60){s=$1} if(s && !e && l>300){e=$1}} END{print (e&&s)?e-s:0}')
  (( gap < 0.2 )) && ok "alert to music is smooth (gap ${gap}s)" || bad "alert to music is smooth" "empty for ${gap}s"
fi

# 12. Nothing crashed or restarted during the run.
CRASHES_AFTER=$(ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -c "^Island" || true)
[[ $(islandpid) == $PID && $CRASHES_AFTER == $CRASHES_BEFORE ]] && ok "no crash or restart during the run" \
  || bad "no crash or restart during the run"

# 13. Every setting the run changed is back as it was.
restore
wrong=()
for kv in "${SAVED[@]}"; do
  k=${kv%%=*}; v=${kv#*=}
  [[ $(defaults read local.island.notch "$k" 2>/dev/null || true) == $v ]] || wrong+=($k)
done
SAVED=()                   # put back already: nothing for the exit trap to do
(( ${#wrong} == 0 )) && ok "every changed setting put back" || bad "every changed setting put back" "${(j:, :)wrong}"

print "\n$pass passed, $fail failed, $skip skipped"
(( fail == 0 )) || { print "Failed: ${(j:, :)failed}"; exit 1; }
