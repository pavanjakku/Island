#!/bin/zsh
# Shows an Island state for testing: expand | collapse | search | query:<text> | close | status | audioapps | stall | lowpower | headphonesgone | play | liveoff | liveon | download | downloadunknown | nodownload | charging | unplug | low | full | headphones | reset
osascript -l JavaScript -e "ObjC.import('Foundation'); \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately('local.island.test', '${1:?usage: ./test.sh <state> (see top of file)}', \$(), true)" >/dev/null
