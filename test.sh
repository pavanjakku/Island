#!/bin/zsh
# Shows an Island state for testing: timer | charging | unplug | low | full | headphones | done
osascript -l JavaScript -e "ObjC.import('Foundation'); \$.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately('local.island.test', '${1:?usage: ./test.sh timer|charging|unplug|low|full|headphones|done}', \$(), true)" >/dev/null
