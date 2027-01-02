#!/bin/sh
# Green menu switch for the speed badge (scripts/menu_switch.sh). Puts the
# hardware decoder back to drawing straight to the cockpit only when 1
# or 2 changed it (an Audi TT keeps its GAL_PLAYER_NVSS_DIRECT=0), and only
# while the route tile and the car data, which need it too, are off
# (direct_free in common.sh).
. "`dirname "$0"`/common.sh"
sh "$PKG/scripts/menu_switch.sh" CLUSTERMAP_SPEED_BADGE 0 now "Speed badge: OFF"
direct_free speed_badge
exit 0
