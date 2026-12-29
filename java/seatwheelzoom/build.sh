#!/bin/bash
# Build ClusterMapSeatWheelZoom.jar: java/vwwheelzoom's cockpit-map state for
# the SEAT MHI2_ER_SEG11_P4709 (MU1447). The class is the same code; only the
# feature flag it gates the stock roller handling on differs: P4709's stock
# MapViewerKombiStateVisible asks isFeatureFlagSet(72), the Skoda P4526's 71
# (tests/seatwheelzoom_check.sh compares the stock class). Nothing is copied:
# the VW sources are built from a temporary tree with that one number changed,
# so java/vwwheelzoom itself is never touched.
#
#   java/seatwheelzoom/build.sh [output dir]    default: build/ at the repo root
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
OUT=${1:-"$ROOT/build"}
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
SEAT_FLAG=72
SRC=de/vw/mib/asl/internal/navigation/map/kombi/MapViewerKombiStateVisible.java

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/java" "$T/out"
cp -R "$ROOT/java/vwwheelzoom" "$ROOT/java/wheelzoom" "$T/java/"
cp -R "$ROOT/tools" "$T/tools"
F="$T/java/vwwheelzoom/src/$SRC"
grep -q 'COCKPIT_ZOOM_FLAG = 71;' "$F" || { echo "ERROR: COCKPIT_ZOOM_FLAG = 71 not found in $SRC"; exit 1; }
sed "s/COCKPIT_ZOOM_FLAG = 71;/COCKPIT_ZOOM_FLAG = $SEAT_FLAG;/" "$F" > "$F.new" && mv "$F.new" "$F"
grep -q "COCKPIT_ZOOM_FLAG = $SEAT_FLAG;" "$F" || { echo "ERROR: flag was not changed"; exit 1; }

bash "$T/java/vwwheelzoom/build.sh" "$T/out" >/dev/null 2>&1 || true   # its last line only lists the jar with unzip
[ -f "$T/out/ClusterMapVWWheelZoom.jar" ] || { bash "$T/java/vwwheelzoom/build.sh" "$T/out"; exit 1; }
rm -f "$OUT/ClusterMapSeatWheelZoom.jar"
mv "$T/out/ClusterMapVWWheelZoom.jar" "$OUT/ClusterMapSeatWheelZoom.jar"
echo "Built $OUT/ClusterMapSeatWheelZoom.jar: java/vwwheelzoom with feature flag $SEAT_FLAG"
