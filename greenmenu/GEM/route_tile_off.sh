#!/bin/sh
# Green menu switch for the route tile (scripts/menu_switch.sh). Puts back
# what ON changed: the Android Auto version (from the next connection) and the
# hardware decoder's direct drawing, the latter only while the speed badge and
# the car data, which need it off as well, are off too (direct_free, common.sh).
. "`dirname "$0"`/common.sh"
CONF=/mnt/app/eso/lib/gal_dualscreen/gal_dualscreen.conf
# The mark is on the unit, not the card: the install writes it too (enable_hook.sh).
MINOR_MARK=/mnt/app/eso/lib/gal_dualscreen/route_tile_minor.mark
sh "$PKG/scripts/menu_switch.sh" CLUSTERMAP_ROUTE_TILE 0 now "Route tile: OFF"
if grep -q '^[ 	]*GAL_NAV_ROUTE_STATE[ 	]*=[ 	]*1' "$CONF" 2>/dev/null; then
    sh "$PKG/scripts/menu_switch.sh" GAL_NAV_ROUTE_STATE 0 phone "Route data for the tile: off"
fi
if [ -f "$MINOR_MARK" ]; then
    OLD=`sed -n '1p' "$MINOR_MARK" 2>/dev/null`
    case "$OLD" in [2-5]) ;; *) OLD=5 ;; esac
    # only the 1.6 the tile asked for: a version set since then stays
    if grep -q '^[ 	]*GAL_DUALSCREEN_AAP_MINOR[ 	]*=[ 	]*6[ 	]*$' "$CONF" 2>/dev/null; then
        sh "$PKG/scripts/menu_switch.sh" GAL_DUALSCREEN_AAP_MINOR "$OLD" phone "Android Auto 1.$OLD again, as before the route tile"
    fi
    case $? in
        0|3)
            mount -uw /mnt/app 2>/dev/null
            rm -f "$MINOR_MARK"
            mount -ur /mnt/app 2>/dev/null ;;
    esac
fi
direct_free route_tile
exit 0
