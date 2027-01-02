#!/bin/sh
# Green menu: car data place, "Size with the MMI knob" (speed_place.sh car s).
. "`dirname "$0"`/common.sh"
sh "$PKG/GEM/speed_place.sh" car s
exit 0
