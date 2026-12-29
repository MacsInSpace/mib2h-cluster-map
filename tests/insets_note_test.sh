#!/bin/sh
# The installer's note about top and bottom insets that the window never shows
# (#96, #258): said about numbers the owner wrote, not about the tested values.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd); T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; FAILS=0
{ echo '. "$ROOT/scripts/lib_cluster_frame.sh"; frame_geometry $MAP_W $MAP_H $FULL $HD720 0'
  sed -n '/^CONF_DPI=/,/^# GAL_PLAYER_DECODER=auto (the shipped value)/p' "$ROOT/scripts/enable_hook.sh"; } > "$T/block.sh"
export ROOT
# check <window w> <window h> <full frame> <720p> <insets on the card> <lines hidden, or "none" for no note>
check() {
    { echo GAL_SECONDARY_DPI=125; echo "GAL_SECONDARY_INSETS=$5"; } > "$T/gal_dualscreen.conf"
    got=$(MAP_W=$1 MAP_H=$2 FULL=$3 HD720=$4 CAR_DPI=125 CAR_INSETS=40,40,127,127 PRELOAD_WRITE_DIR=$T \
        sh -eu "$T/block.sh" | sed -n 's/^NOTE: .* is \([0-9]*\) or less\.$/\1/p')
    [ "${got:-none}" = "$6" ] || { echo "FAIL: $1x$2 full=$3 720p=$4 $5: ${got:-none}, not $6"; FAILS=1; }
}
check 800 298 0 0 auto none
check 800 298 0 0 40,90,127,127 91
check 800 298 0 0 100,91,127,127 91
check 800 298 0 0 110,131,127,127 none
check 800 298 1 0 auto 91
check 1010 376 0 0 60,127,127,127 91
check 1010 376 0 1 40,40,127,127 none
check 1440 455 0 0 5,140,127,127 114
check 1440 455 1 0 120,120,127,127 none
check 800 480 0 0 52,82,127,127 none
[ $FAILS -eq 0 ] && echo INSETS_NOTE_TEST_OK
exit $FAILS
