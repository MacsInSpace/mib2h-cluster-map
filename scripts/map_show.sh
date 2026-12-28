#!/bin/sh
# Green menu > ClusterMap > 7 and the settings page: undoes map_hide.sh.
OFF=${MAP_HIDE_TEST_FILE:-/tmp/clustermap.off}
if [ ! -f "$OFF" ]; then
    echo "The phone's map was not hidden. Nothing changed."
    exit 0
fi
rm -f "$OFF"
if [ -f "$OFF" ]; then
    echo "Could not remove $OFF. Restart the unit: that brings the map back."
else
    echo "The phone's map comes back in a few seconds, if Android Auto or CarPlay is connected."
fi
exit 0
