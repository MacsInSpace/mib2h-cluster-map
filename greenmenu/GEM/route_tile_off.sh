#!/bin/sh
# Green menu switch for the route tile (scripts/menu_switch.sh). Puts back
# what ON changed: the Android Auto version (from the next connection) and the
# hardware decoder's direct drawing, the latter only while the speed badge,
# which needs it off as well, is off too.
. "`dirname "$0"`/common.sh"
CONF=/mnt/app/eso/lib/gal_dualscreen/gal_dualscreen.conf
# Both marks are on the unit, not the card: the install writes the first one
# too (enable_hook.sh), and the settings page hands over the second
# (apply_setting.sh).
MINOR_MARK=/mnt/app/eso/lib/gal_dualscreen/route_tile_minor.mark
DIRECT_MARK=/mnt/app/eso/lib/gal_dualscreen/route_tile_direct.mark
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
if [ -f "$DIRECT_MARK" ]; then
    BADGE=`sed -n 's/^[ 	]*CLUSTERMAP_SPEED_BADGE[ 	]*=[ 	]*\([0-9]*\).*/\1/p' "$CONF" 2>/dev/null | sed -n '1p'`
    if [ "$BADGE" = 1 ]; then
        # the badge needs it too: its OFF puts it back
        mount -uw /mnt/app 2>/dev/null
        mv -f "$DIRECT_MARK" /mnt/app/eso/lib/gal_dualscreen/speed_badge_direct.mark
        mount -ur /mnt/app 2>/dev/null
    else
        sh "$PKG/scripts/menu_switch.sh" GAL_PLAYER_NVSS_DIRECT 1 phone "Hardware decoder: draws straight to the cockpit again"
        case $? in
            0|3)
                mount -uw /mnt/app 2>/dev/null
                rm -f "$DIRECT_MARK"
                mount -ur /mnt/app 2>/dev/null ;;
        esac
    fi
fi
exit 0
