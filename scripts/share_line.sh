#!/bin/sh
# One line with this car's map sizes, to copy into an issue: the settings page
# ("Numbers to share") shows the last line this prints, and the install report,
# the green menu's Status and the saved logs have it too. Reads only. The
# firmware's name and sizes, nothing about the owner, the phone or the car.
#
#   SIZES <train> <window> <picture> AA <dpi> <insets> [large ..] [sport ..] CP <size> <insets> from=<who>
#
# Insets are top,bottom,left,right; "px" behind them: pixels of the cockpit
# window (the fit to dials, CarPlay), otherwise GAL_SECONDARY_INSETS' own count.
# from: own (the owner's), owners (confirmed on this car), vw-owners (the same
# window on a VW), index (the car maker's own free area), general (a guess).
CONF=${1:-/mnt/app/eso/lib/gal_dualscreen/gal_dualscreen.conf}
if [ ! -r "$CONF" ]; then echo "The cluster map is not installed."; exit 1; fi
now() { sed -n "s/^$1=\([^ 	]*\)[ 	]*\$/\1/p" "$CONF" 2>/dev/null | sed -n 1p; }
TRAIN=
for f in /net/rcc/dev/shmem/version.txt /dev/shmem/version.txt; do
    if [ -r "$f" ]; then
        TRAIN=`sed -n 's/^.*Current train = *[^A-Za-z0-9]*\([A-Za-z0-9_]*\).*$/\1/p' "$f" | sed -n 1p`
        break
    fi
done
# One view: the owner's or make's insets, or the fit's cockpit pixels.
view()   # $1: name of the insets' line, $2: of the fit's
{
    V=`now $2`
    if [ -n "$V" ]; then echo "${V#*:}px"; else now $1; fi
}
DPI=`now GAL_SECONDARY_DPI`; INS=`now GAL_SECONDARY_INSETS`
LINE="SIZES ${TRAIN:-unknown} `now GAL_PLAYER_WINDOW` `now CLUSTERMAP_PICTURE` AA $DPI `view GAL_SECONDARY_INSETS GAL_SECONDARY_FIT_CLASSIC`"
V=`view GAL_SECONDARY_LARGE_INSETS GAL_SECONDARY_FIT_LARGE`
if [ -n "$V" ]; then LINE="$LINE large $V"; fi
V=`view GAL_SECONDARY_SPORT_INSETS GAL_SECONDARY_FIT_SPORT`
if [ -n "$V" ]; then LINE="$LINE sport $V"; fi
if [ "`now CLUSTERMAP_CARPLAY`" = 1 ]; then
    LINE="$LINE CP `now CLUSTERMAP_CARPLAY_SCALE` `now CLUSTERMAP_CARPLAY_TOP`,`now CLUSTERMAP_CARPLAY_BOTTOM`,`now CLUSTERMAP_CARPLAY_LEFT`,`now CLUSTERMAP_CARPLAY_RIGHT`px"
fi
# Changed since the install (the page's sliders): the owner's own by now.
FROM=`now CLUSTERMAP_SIZES_FROM`
WAS=${FROM#*:}; FROM=${FROM%%:*}
if [ -n "$FROM" ] && [ "$WAS" != "$DPI:$INS" ]; then FROM=own; fi
echo "$LINE from=${FROM:-unknown}"
