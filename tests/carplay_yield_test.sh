#!/bin/sh
# The CarPlay supervisor gives the cockpit window to another app while
# /tmp/clustermap.yield is there, and takes it back afterwards (#386).
# Runs the real carplay_cluster.sh with its paths moved to a scratch folder.
set -u
cd "$(dirname "$0")/.." || exit 1
SH=${1:-bash}
T=$(mktemp -d)
FAIL=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; FAIL=1; fi; }
# /tmp first: on Linux the scratch folder is itself under /tmp.
sed -e "s|/tmp/|$T/|g" -e "s|^PATH=.*|PATH=$PATH|" -e "s|^PLAYER=.*|PLAYER=$T/player|" \
    -e "s|^YIELD_MAX=[0-9]*|YIELD_MAX=6|" -e "s|^COVER=.*|COVER=$T/none|" \
    -e 's|% 30|% 2|' carplay/carplay_cluster.sh > "$T/sup.sh"
cat > "$T/player" <<P
#!/bin/sh
echo start >> "$T/starts"
trap 'rm -f "$T/up"; exit 0' TERM
: > "$T/up"
while :; do sleep 0.2; done
P
chmod +x "$T/player"
sleep 120 & OWNER=$!
echo streaming > "$T/mibr-carplay111.state"
$SH "$T/sup.sh" $OWNER > "$T/log" 2>&1 & SUP=$!
sleep 3
ok "player runs while CarPlay streams" '[ -f "$T/up" ]'
: > "$T/clustermap.yield"
sleep 4
ok "yield file: player stopped" '[ ! -f "$T/up" ]'
rm -f "$T/clustermap.yield"
sleep 3
ok "yield file removed: player back" '[ -f "$T/up" ] && [ $(wc -l < "$T/starts") -eq 2 ]'
: > "$T/clustermap.yield"
for y in 01 02 03 04; do sleep 3; touch -t 2001${y}010000 "$T/clustermap.yield"; done
ok "touched file: kept past its time" '[ -f "$T/clustermap.yield" ] && [ ! -f "$T/up" ]'
sleep 14
ok "untouched file: removed, player back" '[ ! -f "$T/clustermap.yield" ] && [ -f "$T/up" ]'
: > "$T/clustermap.off"
sleep 16
ok "hidden by the owner: player stopped, no time limit" '[ -f "$T/clustermap.off" ] && [ ! -f "$T/up" ]'
rm -f "$T/clustermap.off"
sleep 3
ok "shown again: player back" '[ -f "$T/up" ]'
ok "a yield is not a player failure" '! grep -q "failed" "$T/log"'
kill $OWNER; wait $OWNER 2>/dev/null; wait $SUP
ok "supervisor and player end with CarPlay" '[ ! -f "$T/up" ]'
[ $FAIL = 0 ] || sed 's/^/     /' "$T/log"
rm -rf "$T"
[ $FAIL = 0 ] && echo CARPLAY_YIELD_OK
exit $FAIL
