#!/bin/sh
# Green menu: car data place, "Move vertically with the MMI knob" (speed_place.sh car v).
. "`dirname "$0"`/common.sh"
sh "$PKG/GEM/speed_place.sh" car v
exit 0
