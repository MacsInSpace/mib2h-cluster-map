#!/bin/bash
# Check build/ClusterMapSeatWheelZoom.jar against a converted stock lsd.jar of
# MHI2_ER_SEG11_P4709 (lsd.jxe 55712574 bytes) or P4708 (55712590 bytes):
#
#   tests/seatwheelzoom_check.sh /path/to/P4709-lsd.jar
#
# 1. The stock MapViewerKombiStateVisible asks isFeatureFlagSet(72), the flag
#    this jar's copy of the roller handling is built with.
# 2. tests/vwwheelzoom_check.sh's checks (fit of the replacement, references,
#    verifier, reflected members) against this jar.
# Make the lsd.jar with jxe2jar and keep it out of the repository.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -eq 1 ] && [ -r "$1" ] || { echo "usage: $0 <stock lsd.jar>"; exit 2; }
JAR="$ROOT/build/ClusterMapSeatWheelZoom.jar"
[ -r "$JAR" ] || "$ROOT/java/seatwheelzoom/build.sh"
C=de/vw/mib/asl/internal/navigation/map/kombi/MapViewerKombiStateVisible

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/stock" "$T/ours"
(cd "$T/stock" && jar xf "$(cd "$(dirname "$1")" && pwd)/$(basename "$1")" "$C.class")
(cd "$T/ours" && jar xf "$(cd "$(dirname "$JAR")" && pwd)/$(basename "$JAR")" "$C.class")
flag_of() {
    # stock: bipush N before the isFeatureFlagSet call; ours: bipush N before new Integer(N) fed to it by reflection
    javap -c -p "$T/$1/$C.class" | grep -B6 -E 'isFeatureFlagSet|Integer."<init>"' | sed -n 's/.*bipush *\([0-9]*\).*/\1/p' | head -1
}
STOCK=$(flag_of stock)
OURS=$(flag_of ours)
echo "feature flag: stock $STOCK, ours $OURS"
[ "$STOCK" = 72 ] && [ "$OURS" = 72 ] || { echo "SEATWHEELZOOM_FLAG_MISMATCH"; exit 1; }

WHEELZOOM_CHECK_JAR="$JAR" "$ROOT/tests/vwwheelzoom_check.sh" "$1"
WHEELZOOM_TEST_FLAG=72 "$ROOT/tests/vwwheelzoom_logic_test.sh" "$JAR"
echo SEATWHEELZOOM_OK
