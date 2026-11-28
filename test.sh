#!/bin/zsh
# Shows an Island state for testing: timer | event | expand | collapse | search | query:<text> | close | status | drop | droptarget | nodrop | charging | unplug | low | full | headphones | done | reset
osascript -l JavaScript -e "ObjC.import('Foundation'); \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately('local.island.test', '${1:?usage: ./test.sh <state> (see top of file)}', \$(), true)" >/dev/null
