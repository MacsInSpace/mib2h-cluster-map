#!/bin/sh
# Green menu: the car data's settings, what the car sends now and the last
# lines of its log.
. "`dirname "$0"`/common.sh"
CONF=/mnt/app/eso/lib/gal_dualscreen/gal_dualscreen.conf
setting()
{
    v=`sed -n "s/^[ 	]*$1[ 	]*=[ 	]*\([^ 	]*\).*/\1/p" "$CONF" 2>/dev/null | sed -n '1p'`
    echo "${v:-$2}"
}
echo "CLUSTERMAP_CAR_DATA: `setting CLUSTERMAP_CAR_DATA 0` (1 = on)"
echo "CLUSTERMAP_CAR_DATA_STYLE: `setting CLUSTERMAP_CAR_DATA_STYLE 0` (1 = round, 2 = horizontal, 0 = this cockpit's own)"
echo "CLUSTERMAP_CAR_DATA_BAR: `setting CLUSTERMAP_CAR_DATA_BAR auto`"
echo "GAL_PLAYER_NVSS_DIRECT: `setting GAL_PLAYER_NVSS_DIRECT 1` (1 = not drawn with the hardware decoder)"
if sh "$PKG/lsd_jar.sh" loaded ClusterMapSpeed.jar; then
    echo "Its jar: loaded (ClusterMapSpeed.jar)"
else
    echo "Its jar: not loaded; install again (ClusterMap > 2) and reboot."
fi
if [ -r /tmp/clustermap-cardata.state ]; then
    echo "From the car now (seq, bar 0 none 1 bar/100 2 % 3 kW 4 Nm 5 l/100 now x10, value, full, average consumption x10, unit, altitude m, seq; -99999 = not known):"
    echo "  `cat /tmp/clustermap-cardata.state`"
else
    echo "From the car: nothing yet."
fi
if [ -r /tmp/clustermap-cardata.where ]; then
    echo "Drawn at (window w h, x y, w h, style): `cat /tmp/clustermap-cardata.where`"
fi
f=/tmp/clustermap-cardata.log
if [ -r "$f" ]; then
    echo "Last lines of $f:"
    tail -12 "$f" | sed 's/^/  /'
fi
exit 0
