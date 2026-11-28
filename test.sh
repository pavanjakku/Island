#!/bin/zsh
# Shows an Island state for testing: expand | collapse | search | query:<text> | close | status | stall | drop | dropshelf | dropairdrop | nodrop | shelfadd:<path> | shelfclear | charging | unplug | low | full | headphones | reset
osascript -l JavaScript -e "ObjC.import('Foundation'); \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately('local.island.test', '${1:?usage: ./test.sh <state> (see top of file)}', \$(), true)" >/dev/null
