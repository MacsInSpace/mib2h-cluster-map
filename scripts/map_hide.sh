#!/bin/sh
# Green menu > ClusterMap > 6 and the settings page: the car's own map on the
# cockpit now, until map_show.sh or the unit restarts. Android Auto and CarPlay
# go on, on the centre screen. The file is in RAM and changes no setting; the
# hook (src/fc_yield.h) and carplay_cluster.sh look for it. Idea and first
# version by jpbp2012.
OFF=${MAP_HIDE_TEST_FILE:-/tmp/clustermap.off}
if ( : > "$OFF" ) 2>/dev/null; then
    echo "The phone's map goes in a few seconds and the car's own map takes the cockpit."
    echo "It stays away until you choose Show the phone's map again, or the unit restarts."
else
    echo "Could not write $OFF. Nothing changed."
fi
exit 0
