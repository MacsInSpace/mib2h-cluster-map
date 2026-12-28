#!/bin/sh
# Green menu: car data place, "Move horizontally with the MMI knob" (speed_place.sh car h).
. "`dirname "$0"`/common.sh"
sh "$PKG/GEM/speed_place.sh" car h
exit 0
