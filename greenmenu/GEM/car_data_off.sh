#!/bin/sh
# Green menu switch for the car data (scripts/menu_switch.sh). Puts back the
# hardware decoder's direct drawing when ON changed it and nothing else needs
# it off (direct_free in common.sh).
. "`dirname "$0"`/common.sh"
sh "$PKG/scripts/menu_switch.sh" CLUSTERMAP_CAR_DATA 0 now "Car data: OFF"
direct_free car_data
exit 0
