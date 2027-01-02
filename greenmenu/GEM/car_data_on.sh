#!/bin/sh
# Green menu switch for the car data over the cockpit map (player/car_data.h,
# fed by CarData in ClusterMapSpeed.jar): the consumption right
# now as a bar, its average and the altitude. The player and the jar read it
# again within a few seconds. ClusterMapCarData 1 runs it for style 1 (round,
# along a dial); car_data_horizontal.sh (2) runs it with 2. Another style has
# another shape, so the place and size go back to that style's own. Drawn with
# OpenGL, so the hardware decoder must decode into memory, as for the speed
# badge; when this has to change that it counts from the next phone
# connection and leaves a mark so OFF puts it back.
. "`dirname "$0"`/common.sh"
CONF=/mnt/app/eso/lib/gal_dualscreen/gal_dualscreen.conf
MARK=/mnt/app/eso/lib/gal_dualscreen/car_data_direct.mark
STYLE=${1:-1}
case "$STYLE" in
    2) NAME="horizontal" ;;
    *) STYLE=1; NAME="round, along a dial" ;;
esac
setting()
{
    sed -n "s/^[ 	]*$1[ 	]*=[ 	]*\([^ 	]*\).*/\1/p" "$CONF" 2>/dev/null | sed -n '1p'
}
sh "$PKG/lsd_jar.sh" loaded ClusterMapSpeed.jar ||
    echo "Note: the jar that reads the car's values (ClusterMapSpeed.jar) is not loaded yet, so there is nothing to show. Install (ClusterMap > 2) and reboot."
OLD=`setting CLUSTERMAP_CAR_DATA_STYLE`
sh "$PKG/scripts/menu_switch.sh" CLUSTERMAP_CAR_DATA_STYLE "$STYLE" now "Car data: $NAME"
sh "$PKG/scripts/menu_switch.sh" CLUSTERMAP_CAR_DATA 1 now "Car data: ON"
if [ "$OLD" != "$STYLE" ]; then
    sh "$PKG/GEM/speed_place.sh" car reset
fi
if [ "`setting GAL_PLAYER_NVSS_DIRECT`" != 0 ]; then
    sh "$PKG/scripts/menu_switch.sh" GAL_PLAYER_NVSS_DIRECT 0 phone "Hardware decoder: decodes into memory, so the car data can be drawn (only matters with the hardware decoder)"
    if [ $? -eq 0 ]; then
        mount -uw /mnt/app 2>/dev/null
        : > "$MARK"
        mount -ur /mnt/app 2>/dev/null
    fi
fi
exit 0
