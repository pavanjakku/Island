#!/bin/zsh
# Shows an Island state for testing: hold | samplemusic | nomusic | tap:playpause | tap:next | tap:previous | tap:clipboard | tap:clip<N> | tap:delete<N> | tap:pin<N> | tap:plain<N> | tap:open<N> | ageclip<N>|ageshots | key:clipboard | copiedfrom:<app path> | drop:<x>,<y> | tap:notice | outputs | expand | collapse | clipboard | close | status | screens | screenalert | screenalert:mirror | screenalert:gone | screenname:<name> | moved:<Pasted|Dropped>:<bundle id> | claudedone | claudeneeds | drivemount | drivemount:<name> | drivemountat:<path> | installed:<app path> | devices:<name>,<pct>,<kind>[,<case pct>[c]];… | devices:none | devices:real | casecharging[:<pct>] | latency:<ms> | latency:real | driveeject | driveyank | wifiname:<name> | joinwifi:<name> | joinwifi | nowoke | net:<online>:<hotspot> | backup:<pct>|backup:done | power:<pct>:<onAC>:<charging>:<minToFull> | pluggedlongago | iconof:<app path> | refreshicons | audioapps | stall | lowpower | hot | hot:critical | hot:none | hot:<app name> | disk:<GB free>[:<GB total>[:<drive name>]] | disk:reset | headphonesgone | play | liveoff | liveon | download | downloadunknown | nodownload | charging | unplug | low | full | headphones | reset | capture:on | capture:off | freeze (Island stops 25 s, the watchdog restarts it) | kblevel | kbup | kbdown (kbup/kbdown change your real keyboard light)
# The state goes to JavaScript as an argument, so names with quotes or apostrophes ("Pavan's iPhone") work.
osascript -l JavaScript - "${1:?usage: ./test.sh <state> (see top of file)}" <<'JS' >/dev/null
function run(argv) {
  ObjC.import('Foundation');
  $.NSDistributedNotificationCenter.defaultCenter
    .postNotificationNameObjectUserInfoDeliverImmediately('local.island.test', argv[0], $(), true);
}
JS
