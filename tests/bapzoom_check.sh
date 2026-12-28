#!/bin/bash
# Check build/ClusterMapBapZoom.jar against converted stock lsd.jars before
# adding their lsd.jxe size to BAPZOOM_LSD_SIZES:
#   tests/bapzoom_check.sh <stock lsd.jar>...
# The jar must have every method of the stock listener interface, the cockpit
# module must take the listener as a service, and the start class must be there.
# The jars are Audi's/Harman's files: keep them out of the repository.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
[ $# -ge 1 ] || { echo "usage: $0 <stock lsd.jar>..."; exit 2; }
P=de.audi.atip.interapp.combi.bap.navi
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
sigs() { javap -s -p -cp "$1" "$2" | awk '/\(.*\);$/ {n=$0; sub(/\(.*/, "", n); sub(/.* /, "", n)} /descriptor: \(/ {print n $2}' | sort; }
sigs "$ROOT/build/ClusterMapBapZoom.jar" local.clustermap.BapZoom > "$T/ours"
fail=0
for J in "$@"; do
    why=
    sigs "$J" $P.CombiBAPServiceNaviListener > "$T/stock"
    [ -s "$T/stock" ] || why="no listener interface"
    miss=$(comm -13 "$T/ours" "$T/stock" | tr '\n' ' ')
    [ -z "$miss" ] || why="$why not in our class: $miss"
    grep -q '^setMapScale(I)V$' "$T/stock" || why="$why no setMapScale(int)"
    javap -c -p -cp "$J" de.audi.app.combi.bap.app.navi.ServiceManagerNavi | grep -q 'AppConnectorNavi.setAppServiceListener' || why="$why cockpit module takes no listener service"
    javap -p -cp "$J" de.audi.app.terminalmode.dsi.androidauto2.DSIAndroidAuto2TransferObjectFactory > /dev/null 2>&1 || why="$why no start class"
    if [ -z "$why" ]; then echo "ok    ${J##*/}"; else echo "FAIL  ${J##*/}: $why"; fail=1; fi
done
exit $fail
