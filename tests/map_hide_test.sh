#!/bin/sh
# scripts/map_hide.sh and map_show.sh (green menu > ClusterMap > 6 and 7), and
# that the hook, the CarPlay supervisor and the uninstall use the same file.
set -u
cd "$(dirname "$0")/.." || exit 1
SH=${1:-sh}
T=$(mktemp -d); F=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; F=1; fi; }
MAP_HIDE_TEST_FILE=$T/off; export MAP_HIDE_TEST_FILE
$SH scripts/map_show.sh > "$T/o"; ok "show with nothing hidden says so" 'grep -q "was not hidden" "$T/o"'
$SH scripts/map_hide.sh > "$T/o"; ok "hide makes the file" '[ -f "$T/off" ]'
$SH scripts/map_hide.sh > "$T/o"; ok "hide twice is harmless" '[ $? = 0 ] && [ -f "$T/off" ]'
$SH scripts/map_show.sh > "$T/o"; ok "show removes it" '[ ! -f "$T/off" ]'
MAP_HIDE_TEST_FILE=$T/none/off $SH scripts/map_hide.sh > "$T/o" 2>&1; ok "no place to write: said, exit 0" '[ $? = 0 ] && grep -q "Nothing changed" "$T/o"'
for x in src/fc_yield.h carplay/carplay_cluster.sh scripts/disable_hook.sh scripts/map_hide.sh scripts/map_show.sh; do
    ok "same file in $x" 'grep -q "/tmp/clustermap\.off" $x'
done
rm -f "$T"/off "$T"/o; rmdir "$T"
[ $F = 0 ] && echo MAP_HIDE_OK
exit $F
