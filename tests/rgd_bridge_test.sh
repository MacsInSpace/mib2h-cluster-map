#!/bin/bash
# Host verification of the AU57x HUD/cluster route guidance reader
# (ClusterMapGfxKeep.jar) against stand-ins of the stock classes:
#  1. SideStreets and ManeuverMapper: intersection and roundabout side-street
#     rays, motorway EXIT_LEFT/EXIT_RIGHT icons, the keep left/right fork
#     icon, and the distance bar, which counts the metres down from 200 (300
#     on motorway turn-offs) like the car's own navigation.
#  2. GfxKeep: the stock path (ClusterService.updateRgActive, updateRGIString,
#     refreshDistanceToNextManeuver, travelParameters), torn reads (end=<seq>
#     must be the last line), rgActive re-assertion, reroute hold, the 800 ms
#     zero-state grace, no direct DDP2 writes unless CLUSTERMAP_RGD_PATH=direct,
#     and the reader staying off without GAL_NAV_RGD_STATE=1.
# Uses the unit's /tmp file names on the host, saved and put back.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/java/gfxkeep/build.sh" "$ROOT/build" >/dev/null

T=$(mktemp -d)
SAVED_FILES="/tmp/clustermap-rgd.state /tmp/clustermap-rgd.disabled /tmp/clustermap-gfxstate.log /tmp/clustermap-gfxkeep-off /tmp/mibr-carplay111.state /tmp/carplay_cluster.pid /tmp/gal_dualscreen.conf"
for sf in $SAVED_FILES; do
    [ -e "$sf" ] && mv "$sf" "$T/$(basename "$sf").saved"
done
cleanup() {
    rm -f $SAVED_FILES
    for sf in $SAVED_FILES; do
        [ -e "$T/$(basename "$sf").saved" ] && mv "$T/$(basename "$sf").saved" "$sf"
    done
    rm -rf "$T"
}
trap cleanup EXIT

# 1. SideStreets and ManeuverMapper
cat > "$T/TestMapper.java" <<'EOF'
import java.util.Arrays;
import local.clustermap.ManeuverMapper;
import local.clustermap.SideStreets;

public class TestMapper {
    public static void main(String[] args) throws Throwable {
        int[] left = ManeuverMapper.map(ManeuverMapper.MT_LEFT_TURN, -90, 0, 1, true);
        if (left[0] != ManeuverMapper.TURN || left[1] != ManeuverMapper.DIR_LEFT) {
            throw new IllegalStateException("LEFT_TURN failed: " + left[0] + "," + left[1]);
        }

        /* Exact K3663 native RGI capture parity: right turn (+90) with side street left (-90) -> [13, 192, -1, 64] */
        int[] right = ManeuverMapper.map(ManeuverMapper.MT_RIGHT_TURN, 90, 0, 1, true);
        short[] rgiRightCross = ManeuverMapper.buildDdp2RgiStream(
                right[0], right[1], ManeuverMapper.MT_RIGHT_TURN, 0, 1, new int[] {-90}, 90, true, true);
        if (!Arrays.equals(rgiRightCross, new short[] {13, 192, -1, 64})) {
            throw new IllegalStateException("Right cross RGI mismatch: " + Arrays.toString(rgiRightCross));
        }

        /* SideStreets disabled -> [13, 192] */
        short[] rgiNoSide = ManeuverMapper.buildDdp2RgiStream(
                right[0], right[1], ManeuverMapper.MT_RIGHT_TURN, 0, 1, new int[] {-90}, 90, true, false);
        if (!Arrays.equals(rgiNoSide, new short[] {13, 192})) {
            throw new IllegalStateException("Disabled side streets mismatch: " + Arrays.toString(rgiNoSide));
        }

        /* Motorway off-ramp icons (EXIT_LEFT=16 / EXIT_RIGHT=15) + fixed side street [0] */
        int[] rampL = ManeuverMapper.map(ManeuverMapper.MT_OFF_RAMP, -30, 0, 1, true);
        if (rampL[0] != ManeuverMapper.EXIT_LEFT || rampL[1] != ManeuverMapper.DIR_SLIGHT_LEFT) {
            throw new IllegalStateException("MT_OFF_RAMP LHT failed: " + Arrays.toString(rampL));
        }
        short[] rgiRampL = ManeuverMapper.buildDdp2RgiStream(
                rampL[0], rampL[1], ManeuverMapper.MT_OFF_RAMP, 0, 1, null, -30, true, true);
        if (!Arrays.equals(rgiRampL, new short[] {16, 32, -1, 0})) {
            throw new IllegalStateException("MT_OFF_RAMP RGI failed: " + Arrays.toString(rgiRampL));
        }
        int[] hwyR = ManeuverMapper.map(ManeuverMapper.MT_HIGHWAY_OFF_RAMP_RIGHT, 1000, 0, 0, false);
        if (hwyR[0] != ManeuverMapper.EXIT_RIGHT || hwyR[1] != ManeuverMapper.DIR_SLIGHT_RIGHT) {
            throw new IllegalStateException("MT_HIGHWAY_OFF_RAMP_RIGHT failed: " + Arrays.toString(hwyR));
        }

        /* Keep left / right: the car's own navigation draws the fork icon,
         * [19,64] / [19,192], with no side-street rays (A6 C7.5 drive log). */
        int[] keepR = ManeuverMapper.map(ManeuverMapper.MT_KEEP_RIGHT, 1000, 0, 0, false);
        int[] keepL = ManeuverMapper.map(ManeuverMapper.MT_KEEP_LEFT, 1000, 0, 0, false);
        if (keepR[0] != ManeuverMapper.FORK_2 || keepR[1] != ManeuverMapper.DIR_RIGHT
                || keepL[0] != ManeuverMapper.FORK_2 || keepL[1] != ManeuverMapper.DIR_LEFT) {
            throw new IllegalStateException("MT_KEEP_LEFT/RIGHT fork failed: "
                    + Arrays.toString(keepL) + " " + Arrays.toString(keepR));
        }
        short[] rgiKeepR = ManeuverMapper.buildDdp2RgiStream(
                keepR[0], keepR[1], ManeuverMapper.MT_KEEP_RIGHT, 0, 0, null, 1000, false, true);
        if (!Arrays.equals(rgiKeepR, new short[] {19, 192})) {
            throw new IllegalStateException("MT_KEEP_RIGHT RGI failed: " + Arrays.toString(rgiKeepR));
        }
        /* No rays even when the phone sends the junction (CarPlay can). */
        short[] rgiKeepRays = ManeuverMapper.buildDdp2RgiStream(
                keepR[0], keepR[1], ManeuverMapper.MT_KEEP_RIGHT, 0, 0, new int[] {-90}, 30, true, true);
        if (!Arrays.equals(rgiKeepRays, new short[] {19, 192})) {
            throw new IllegalStateException("MT_KEEP_RIGHT with junction RGI failed: " + Arrays.toString(rgiKeepRays));
        }

        /* Roundabout LHT with side streets at -90 and +90, exiting straight (0 deg) */
        int[] rbtLht = ManeuverMapper.map(ManeuverMapper.MT_ROUNDABOUT_EXIT_1 + 1, 0, -1, 1, true);
        if (rbtLht[0] != ManeuverMapper.ROUNDABOUT_TRS_LEFT || rbtLht[1] != ManeuverMapper.DIR_STRAIGHT) {
            throw new IllegalStateException("ROUNDABOUT LHT failed: " + rbtLht[0] + "," + rbtLht[1]);
        }
        short[] rgiRbt = ManeuverMapper.buildDdp2RgiStream(
                rbtLht[0], rbtLht[1], ManeuverMapper.MT_ROUNDABOUT_EXIT_1 + 1, -1, 1,
                new int[] {-90, 90}, 0, true, true);
        if (!Arrays.equals(rgiRbt, new short[] {22, 0, -1, 64, 192})) {
            throw new IllegalStateException("Roundabout side streets mismatch: " + Arrays.toString(rgiRbt));
        }

        /* Enter roundabout fixed side street: LHT=192, RHT=64 */
        int[] enterLht = SideStreets.calcSideStreetDirections(ManeuverMapper.MT_ENTER_ROUNDABOUT, 0, 1, null, 1000);
        int[] enterRht = SideStreets.calcSideStreetDirections(ManeuverMapper.MT_ENTER_ROUNDABOUT, 0, 0, null, 1000);
        if (!Arrays.equals(enterLht, new int[] {192}) || !Arrays.equals(enterRht, new int[] {64})) {
            throw new IllegalStateException("ENTER_ROUNDABOUT fixed side streets failed");
        }

        /* Distance bar: the HUD draws bargraph / 200 as the distance still to
         * go. The car's own navigation shows it from 200 m, full, and empties it
         * toward the turn (A6 C7.5, #215): remaining metres, hidden above 200.
         * On motorway turn-offs it starts at 300 m, so off-ramps and keep
         * left/right scale 300 m to the full bar: metres * 2 / 3. */
        int[][] bars = {
            {ManeuverMapper.MT_LEFT_TURN, 150, 150},
            {ManeuverMapper.MT_LEFT_TURN, 200, 200},
            {ManeuverMapper.MT_LEFT_TURN, 201, -1},
            {ManeuverMapper.MT_LEFT_TURN, 250, -1},
            {ManeuverMapper.MT_LEFT_TURN, 450, -1},
            {ManeuverMapper.MT_LEFT_TURN, 1, 1},
            {ManeuverMapper.MT_LEFT_TURN, 0, 0},
            {ManeuverMapper.MT_SLIGHT_RIGHT_TURN, 250, -1},
            {ManeuverMapper.MT_OFF_RAMP, 120, 80},
            {ManeuverMapper.MT_HIGHWAY_OFF_RAMP_RIGHT, 800, -1},
            {ManeuverMapper.MT_HIGHWAY_OFF_RAMP_RIGHT, 301, -1},
            {ManeuverMapper.MT_HIGHWAY_OFF_RAMP_RIGHT, 300, 200},
            {ManeuverMapper.MT_HIGHWAY_OFF_RAMP_RIGHT, 150, 100},
            {ManeuverMapper.MT_HIGHWAY_OFF_RAMP_RIGHT, 0, 0},
            {ManeuverMapper.MT_HIGHWAY_OFF_RAMP_LEFT, 250, 166},
            {ManeuverMapper.MT_KEEP_RIGHT, 300, 200},
            {ManeuverMapper.MT_KEEP_LEFT, 240, 160},
            {ManeuverMapper.MT_KEEP_LEFT, 301, -1},
            {ManeuverMapper.MT_FOLLOW_ROAD, 100, -1},
            {ManeuverMapper.MT_NOT_SET, 100, -1},
            /* Google Maps sends "start route" at 0 m when a route starts and
             * after each reroute, sometimes for minutes: not a turn, no bar. */
            {ManeuverMapper.MT_START_ROUTE, 0, -1},
            {ManeuverMapper.MT_START_ROUTE, 150, -1},
            {ManeuverMapper.MT_START_ROUTE_WITH_U_TURN, 150, 150},
        };
        for (int i = 0; i < bars.length; i++) {
            int got = ManeuverMapper.computeBargraph(bars[i][0], bars[i][1], true);
            if (got != bars[i][2]) {
                throw new IllegalStateException("Bargraph mt=" + bars[i][0] + " dist=" + bars[i][1]
                        + " expected " + bars[i][2] + ", got " + got);
            }
        }
        if (ManeuverMapper.computeBargraph(ManeuverMapper.MT_LEFT_TURN, 100, false) != -1
                || ManeuverMapper.computeBargraph(ManeuverMapper.MT_LEFT_TURN, -5, true) != -1) {
            throw new IllegalStateException("Bargraph shown without a distance");
        }
        System.out.println("RGD_JAVA_MAPPER_OK");

    }
}
EOF
javac -cp "$ROOT/build/ClusterMapGfxKeep.jar" -d "$T" "$T/TestMapper.java"
java -cp "$ROOT/build/ClusterMapGfxKeep.jar:$T" TestMapper

# 2. Deterministic GfxKeep StockBridge, re-assert, reroute hold, end=1, and auto-fallback test
mkdir -p "$T/stockfakes" "$T/rgdrun"
cat > "$T/stockfakes/State.java" <<'EOF'
package de.audi.tghu.navi.app;

public final class State {
    public static int view = 2;
    public static boolean simulateConfirmFrame5 = true;
    public static int frame5Req = 0;
    public static int activeNaviFrame = 6;
    public static int rgActiveCalls = 0;
    public static boolean lastRgActiveArg = false;
    public static short[] lastStockRgi;
    public static String lastCurrentStreet = "";
    public static String lastTurnStreet = "";
    public static int refreshDistCalls = 0;
    public static int lastDestDist = -1;
    public static long lastRttMs = -1L;
    public static boolean lastRttValid = false;
    public static boolean lastEtaValid = false;
    public static long lastEtaMs = -1L;
    public static int etaCalls = 0;
    /* What the cockpit was told last: the arrival time or the time left. */
    public static String lastTimeKind = "";
    public static int travelFlushCalls = 0;
    public static int directManeuverCalls = 0;
    public static String lastDirectCell0 = "";
    public static String lastDirectCell1 = "";
    public static org.dsi.ifc.komoview.RouteInfoElement lastRouteInfo;
    public static int directFrame5Req = -1;
    /* The cockpit's NAV tab: what the car's own screen has for it, what was sent. */
    public static String ownNavTab = "<121>NAV";
    public static String sentNavTab = "";
    public static int navTabUpdates = 0;
    public static int timeFormat = 10;
    /* Each of these redraws something in the cockpit, changed or not. */
    public static int rgiCalls = 0;
    /* The car's parts can be missing or fail for a moment. */
    public static boolean noCluster = false;
    public static boolean failTab = false;
    public static boolean failEta = false;
    public static boolean failFrame = false;
    public static boolean noDsi = false;
    public static boolean noKomo = false;
    public static int tabTries = 0;
    public static int directBarCalls = 0;
    public static String komoEta = "";
}
EOF

cat > "$T/stockfakes/Navigation.java" <<'EOF'
package de.audi.tghu.navi.app;
import de.audi.atip.base.IFrameworkAccess;
import de.audi.tghu.navi.app.cluster.ClusterService;
import de.audi.tghu.navi.app.cluster.GfxStreamController;

public final class Navigation {
    private static final Navigation INSTANCE = new Navigation();
    private static final IFrameworkAccess FW = new IFrameworkAccess();
    private final ClusterService cs = new ClusterService();
    private final GfxStreamController gsc = new GfxStreamController();
    public static Navigation getInstance() { return INSTANCE; }
    public static IFrameworkAccess getFramework() { return FW; }
    public ClusterService getClusterService() { return State.noCluster ? null : cs; }
    public GfxStreamController getGfxStreamController() { return gsc; }
}
EOF

cat > "$T/stockfakes/IFrameworkAccess.java" <<'EOF'
package de.audi.atip.base;
import de.audi.atip.sysapp.ISysApp;
public class IFrameworkAccess {
    private final ISysApp sys = new ISysApp();
    public ISysApp getSysApp() { return sys; }
}
EOF

cat > "$T/stockfakes/ISysApp.java" <<'EOF'
package de.audi.atip.sysapp;
import de.audi.atip.hmi.modelaccess.ChoiceModelApp;
public class ISysApp {
    private final ChoiceModelApp m = new ChoiceModelApp();
    public ChoiceModelApp getChoiceModelApp(int id) { return m; }
}
EOF

cat > "$T/stockfakes/ChoiceModelApp.java" <<'EOF'
package de.audi.atip.hmi.modelaccess;
import de.audi.tghu.navi.app.State;
public class ChoiceModelApp {
    public int getValue() { return State.view; }
    public void setValue(int v) { State.view = v; }
}
EOF

cat > "$T/stockfakes/ModelGroup.java" <<'EOF'
package de.audi.atip.hmi.model;
import de.audi.tghu.navi.app.State;
public class ModelGroup {
    public void flush() { State.travelFlushCalls++; }
}
EOF

cat > "$T/stockfakes/Distance.java" <<'EOF'
package de.audi.atip.metrics;
public class Distance {
    private float km;
    public void setValue(float v) { km = v; }
    public String formatByMode(int mode) {
        int m = Math.round(km * 1000.0f);
        return m >= 1000 ? ((m / 100) / 10.0f) + " km" : (m + " m");
    }
}
EOF

cat > "$T/stockfakes/DistanceToNextManeuver.java" <<'EOF'
package org.dsi.ifc.navigation;
public class DistanceToNextManeuver {
    public boolean showDistance;
    public int distance;
    public boolean showBargraph;
    public int bargraph;
    public DistanceToNextManeuver(boolean sd, int d, boolean sb, int b) {
        showDistance = sd; distance = d; showBargraph = sb; bargraph = b;
    }
}
EOF

cat > "$T/stockfakes/DSIResponseContainer.java" <<'EOF'
package de.audi.tghu.navi.app.command;
import org.dsi.ifc.navigation.DistanceToNextManeuver;
public class DSIResponseContainer {
    private static final DSIResponseContainer INST = new DSIResponseContainer();
    public DistanceToNextManeuver lastDtnm;
    public static DSIResponseContainer getInstance() { return INST; }
    public void setDistanceToNextManeuver(DistanceToNextManeuver d) { lastDtnm = d; }
    public DistanceToNextManeuver getDistanceToNextManeuver() { return lastDtnm; }
    public short[] getRGIString() { return null; }
}
EOF

cat > "$T/stockfakes/ManeuverElement.java" <<'EOF'
package org.dsi.ifc.komoview;
public class ManeuverElement {
    public int element;
    public short direction;
    public int attribute;
}
EOF

cat > "$T/stockfakes/RouteInfoElement.java" <<'EOF'
package org.dsi.ifc.komoview;
public class RouteInfoElement {
    public String distanceToElement;
    public String estimatedTimeToElement;
    public String distanceToManeuver;
    public String estimatedTimeToManeuver;
    public int routeInfoElementType;
    public ManeuverElement[] maneuverDescriptor;
    public String turnToStreet;
    public String exitNumber;
}
EOF

cat > "$T/stockfakes/CombiFrameStatusHandler.java" <<'EOF'
package de.audi.tghu.combi.ddp2;
import de.audi.tghu.navi.app.State;
public class CombiFrameStatusHandler {
    public int getFrameStatusRequest(int id) { return id == 5 ? State.frame5Req : 18; }
    public int getActiveNaviFrameID() { return State.activeNaviFrame; }
    public void setActiveNaviFrame(int id) { State.activeNaviFrame = id; }
    public void resetFrameStatus(int id) { if (id == 5) State.frame5Req = -1; }
    public void updateFrame(int app, int id, int req) {
        if (id == 5) {
            State.frame5Req = req;
            State.directFrame5Req = req;
        }
        if (id == 4 && State.failFrame) throw new IllegalStateException("no frame");
        if (id == 4 && req == 2) State.navTabUpdates++;
    }
}
EOF

cat > "$T/stockfakes/CombiCommandQueue.java" <<'EOF'
package de.audi.tghu.combi.ddp2;
import de.audi.tghu.navi.app.State;
public class CombiCommandQueue {
    private final DsiCtrl ctrl = new DsiCtrl();
    public DsiCtrl getDSIController() { return State.noDsi ? null : ctrl; }
    public static class DsiCtrl {
        public void applicationNaviUpdate(int a, int b) {}
        public void setManeuver(int frame, short[] rgi, boolean flag) { State.directManeuverCalls++; }
        public void updateText(int frame, short cell, String txt, short a, boolean b) {
            if (frame == 4) State.tabTries++;
            if (frame == 5 && cell == 0) State.lastDirectCell0 = txt;
            if (frame == 5 && cell == 1) State.lastDirectCell1 = txt;
            if (frame == 4 && State.failTab) throw new IllegalStateException("no tab");
            if (frame == 4 && cell == 2) State.sentNavTab = txt;
        }
        public void setDistanceBar(int frame, short bar, boolean hide, boolean b) { State.directBarCalls++; }
    }
}
EOF

cat > "$T/stockfakes/CombiAppConnector.java" <<'EOF'
package de.audi.tghu.combi.ddp2.fw;
import de.audi.tghu.combi.ddp2.CombiCommandQueue;
import de.audi.tghu.combi.ddp2.CombiFrameStatusHandler;
public class CombiAppConnector {
    private final CombiCommandQueue commandQueue = new CombiCommandQueue();
    private final CombiFrameStatusHandler frameStatusHandler = new CombiFrameStatusHandler();
}
EOF

cat > "$T/stockfakes/CombiSignConverter.java" <<'EOF'
package de.audi.atip.hmi.combi.ddp2;
public class CombiSignConverter {
    public static String convertSign(int id) { return "<" + id + ">"; }
}
EOF

cat > "$T/stockfakes/CombiElementBankDDP2.java" <<'EOF'
package de.audi.atip.hmi.combi.ddp2;
import de.audi.tghu.navi.app.State;
public class CombiElementBankDDP2 {
    private static final CombiElementBankDDP2 INSTANCE = new CombiElementBankDDP2();
    public static CombiElementBankDDP2 getInstance() { return INSTANCE; }
    public Text getFlag(int screen) { return new Text(screen == 11 ? State.ownNavTab : "media"); }
    public static class Text {
        private final String text;
        Text(String text) { this.text = text; }
        public String getText() { return text; }
    }
}
EOF

cat > "$T/stockfakes/DateMetric.java" <<'EOF'
package de.audi.atip.metrics;
import de.audi.tghu.navi.app.State;
public class DateMetric {
    public int getTimeFormat() { return State.timeFormat; }
}
EOF

cat > "$T/stockfakes/GfxStreamController.java" <<'EOF'
package de.audi.tghu.navi.app.cluster;
import de.audi.tghu.navi.app.State;
public class GfxStreamController {
    public void switchViewMode(int v) { State.view = v; }
    public String printGfxStreamStatus() { return "currentViewMode = MAP"; }
}
EOF

cat > "$T/stockfakes/ClusterService.java" <<'EOF'
package de.audi.tghu.navi.app.cluster;
import de.audi.atip.hmi.model.ModelGroup;
import de.audi.atip.metrics.DateMetric;
import de.audi.atip.metrics.Distance;
import de.audi.tghu.combi.ddp2.fw.CombiAppConnector;
import de.audi.tghu.navi.app.State;
import org.dsi.ifc.komoview.RouteInfoElement;

public final class ClusterService {
    private boolean rgActive = false;
    private boolean rgiDataValid = false;
    private final ModelGroup travelParametersGroup = new ModelGroup();
    private final Distance distanceToManeuver = new Distance();
    private final Distance distanceToDestination = new Distance();
    private final CombiAppConnector combiService = new CombiAppConnector();
    private final DateMetric etaDateMetric = new DateMetric();
    private final DSIKOMOManager komoManager = new DSIKOMOManager();

    public void mostAvailable(boolean f) {}
    public void updateRgActive(boolean flag) {
        this.rgActive = flag;
        State.rgActiveCalls++;
        State.lastRgActiveArg = flag;
        if (flag && State.simulateConfirmFrame5) {
            State.frame5Req = 1;
        } else if (!flag) {
            State.frame5Req = 0;
        }
    }
    public void updateCurrentStreet(String s) { State.lastCurrentStreet = s; }
    public void updateTurnToStreet(String s, boolean flag) { State.lastTurnStreet = s; }
    public void updateRGIString(short[] rgi) {
        this.rgiDataValid = rgi != null && rgi.length > 0;
        State.lastStockRgi = rgi;
        State.rgiCalls++;
    }
    public void refreshDistanceToNextManeuver() { State.refreshDistCalls++; }
    public void setRouteInfo(RouteInfoElement[] arr) { State.lastRouteInfo = arr.length == 0 ? null : arr[0]; }
    private void updateDistanceToDestination(int m) { State.lastDestDist = m; }
    private void updateRemainingTravelTime(boolean valid, long ms) {
        State.lastRttValid = valid;
        State.lastRttMs = ms;
        State.lastTimeKind = "left";
    }
    private void updateArrivalTime(boolean valid, long ms) {
        if (State.failEta) throw new IllegalStateException("no arrival");
        State.etaCalls++;
        State.lastEtaValid = valid;
        State.lastEtaMs = ms;
        State.lastTimeKind = "arrival";
    }
    private void setDefaultValues() {}
}
EOF

cat > "$T/stockfakes/DSIKOMOManager.java" <<'EOF'
package de.audi.tghu.navi.app.cluster;
import de.audi.tghu.navi.app.State;
public class DSIKOMOManager {
    private final NavInfo info = new NavInfo();
    public NavInfo getDSIKOMONavInfo() { return State.noKomo ? null : info; }
    public static class NavInfo {
        public void setDistanceToNextManeuver(long d, int unit, boolean valid) {}
        public void setCurrentStreet(String s) {}
        public void setTurnToStreet(String s, String exit) {}
        public void setDistanceToDestination(long d, int unit, boolean valid) {}
        public void setETA(int days, short a, short hour, short minute, boolean valid, boolean b) {
            State.komoEta = valid ? hour + ":" + minute : "none";
        }
    }
}
EOF

javac -nowarn -d "$T/stockfakes" $(find "$T/stockfakes" -name '*.java')

cat > "$T/rgdrun/RunRgdTest.java" <<'EOF'
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.net.URL;
import java.net.URLClassLoader;
import java.util.Arrays;

public class RunRgdTest {
    /* The NAV tab must show this, and the cockpit must have been told to redraw it. */
    private static void tab(Class stateCls, String want, String when) throws Exception {
        String got = (String) stateCls.getField("sentNavTab").get(null);
        if (!want.equals(got)) {
            throw new IllegalStateException("NAV tab " + when + ": \"" + got + "\", not \"" + want + "\"");
        }
        if (stateCls.getField("navTabUpdates").getInt(null) == 0) {
            throw new IllegalStateException("NAV tab " + when + ": sent, but not redrawn");
        }
        stateCls.getField("navTabUpdates").setInt(null, 0);
    }

    private static void same(Class stateCls, String field, int want, String when) throws Exception {
        int got = stateCls.getField(field).getInt(null);
        if (got != want) {
            throw new IllegalStateException(field + " " + when + ": " + got + ", not " + want);
        }
    }

    private static void zero(Class stateCls) throws Exception {
        String[] counters = {"rgiCalls", "refreshDistCalls", "navTabUpdates", "etaCalls", "travelFlushCalls"};
        for (int i = 0; i < counters.length; i++) stateCls.getField(counters[i]).setInt(null, 0);
    }

    static void writeFile(String path, String content) throws Exception {
        FileOutputStream o = new FileOutputStream(path);
        o.write(content.getBytes("UTF-8"));
        o.close();
    }

    static String readLog() throws Exception {
        File f = new File("/tmp/clustermap-gfxstate.log");
        if (!f.exists()) return "";
        byte[] b = new byte[(int) f.length()];
        FileInputStream in = new FileInputStream(f);
        int n = in.read(b);
        in.close();
        return n > 0 ? new String(b, 0, n, "UTF-8") : "";
    }

    public static void main(String[] args) throws Exception {
        URLClassLoader stock = new URLClassLoader(
                new URL[] {new File(args[0]).toURI().toURL()},
                RunRgdTest.class.getClassLoader().getParent());
        URLClassLoader jar = new URLClassLoader(
                new URL[] {new File(args[1]).toURI().toURL()}, stock) {
            protected Class loadClass(String n, boolean r) throws ClassNotFoundException {
                Class c = findLoadedClass(n);
                if (c == null && (n.startsWith("local.") || n.endsWith(".UpdateGfxState"))) {
                    c = findClass(n);
                }
                return c != null ? c : super.loadClass(n, r);
            }
        };

        Class stateCls = stock.loadClass("de.audi.tghu.navi.app.State");
        Class navCls = stock.loadClass("de.audi.tghu.navi.app.Navigation");
        Object cs = navCls.getMethod("getClusterService", new Class[0])
                .invoke(navCls.getMethod("getInstance", new Class[0]).invoke(null, new Object[0]), new Object[0]);
        Field csRgField = cs.getClass().getDeclaredField("rgActive");
        csRgField.setAccessible(true);

        Class gkCls = jar.loadClass("local.clustermap.GfxKeep");
        Constructor gkCtor = gkCls.getDeclaredConstructor(new Class[0]);
        gkCtor.setAccessible(true);
        Object gk = gkCtor.newInstance(new Object[0]);
        Method stepRgd = gkCls.getDeclaredMethod("stepRgd", new Class[] {Long.TYPE, Boolean.TYPE});
        stepRgd.setAccessible(true);

        new FileOutputStream("/tmp/carplay_cluster.pid").close();
        writeFile("/tmp/mibr-carplay111.state", "streaming\n");

        /* 0. Off by default: without GAL_NAV_RGD_STATE=1 in gal_dualscreen.conf
         *    a complete active state file is left alone. */
        String offState =
                "seq=11\nactive=1\nroute_state=1\nmaneuver_type=2\ndist_m=150\ndist_present=1\nend=11\n";
        writeFile("/tmp/clustermap-rgd.state", offState);
        stepRgd.invoke(gk, new Object[] {new Long(1000L), Boolean.FALSE});
        if (stateCls.getField("rgActiveCalls").getInt(null) != 0) {
            throw new IllegalStateException("Reader acted without GAL_NAV_RGD_STATE=1");
        }
        writeFile("/tmp/gal_dualscreen.conf", "#GAL_NAV_RGD_STATE=1\nGAL_NAV_RGD_STATE=0\n");
        stepRgd.invoke(gk, new Object[] {new Long(12000L - 1000L), Boolean.FALSE});
        if (stateCls.getField("rgActiveCalls").getInt(null) != 0) {
            throw new IllegalStateException("Reader acted with GAL_NAV_RGD_STATE=0");
        }
        /* The shipped config is about 40 KB of comments, and an installed one
         * has its settings near the end: the whole file must be read. */
        StringBuffer bigConf = new StringBuffer(48000);
        while (bigConf.length() < 40000) {
            bigConf.append("# a comment line of the kind gal_dualscreen.conf is mostly made of\n");
        }
        bigConf.append("GAL_NAV_RGD_STATE=1\n");
        writeFile("/tmp/gal_dualscreen.conf", bigConf.toString());
        Method refreshCfg = gkCls.getDeclaredMethod("refreshRgdConfig", new Class[] {Long.TYPE, Boolean.TYPE});
        refreshCfg.setAccessible(true);
        refreshCfg.invoke(gk, new Object[] {new Long(12000L), Boolean.TRUE});
        Field cfgOn = gkCls.getDeclaredField("cfgRgdEnabled");
        cfgOn.setAccessible(true);
        if (!cfgOn.getBoolean(gk)) {
            throw new IllegalStateException("GAL_NAV_RGD_STATE=1 after 40 KB of comments was not read");
        }
        Field cfgRead = gkCls.getDeclaredField("lastConfigReadMs");
        cfgRead.setAccessible(true);
        cfgRead.setLong(gk, 0L);

        /* 1. Torn-file & incomplete-write cases:
         *    - empty file
         *    - valid file cut at EVERY byte 0 .. len-1 (including missing final '\n')
         *    - old start + new end (seq=12, end=13) */
        String complete12 =
                "seq=12\nactive=1\nroute_state=1\nprev_route_state=0\nsource_support=1\n" +
                "maneuver_type=2\nturn_angle=90\nangle_present=1\njunction_type=0\njunction_angles=-90\n" +
                "driving_side=1\ndist_m=250\ndist_present=1\nstep_dist_m=300\nstep_dist_present=1\n" +
                "dest_dist_m=3200\ndest_dist_present=1\nrem_sec=420\nrem_present=1\n" +
                "current_road=Pitt Street\nturn_road=George Street\nexit_info=\ndest_name=Home\nsource_name=Apple Maps\nend=12\n";
        for (int cut = 0; cut < complete12.length(); cut++) {
            writeFile("/tmp/clustermap-rgd.state", complete12.substring(0, cut));
            stepRgd.invoke(gk, new Object[] {new Long(10000L + cut), Boolean.FALSE});
            if (stateCls.getField("rgActiveCalls").getInt(null) != 0) {
                throw new IllegalStateException("Truncated state file accepted at cut=" + cut + " of " + complete12.length());
            }
        }
        writeFile("/tmp/clustermap-rgd.state", complete12.replace("end=12\n", "end=13\n"));
        stepRgd.invoke(gk, new Object[] {new Long(10450L), Boolean.FALSE});
        if (stateCls.getField("rgActiveCalls").getInt(null) != 0) {
            throw new IllegalStateException("Torn state file (seq=12, end=13) was not ignored");
        }
        writeFile("/tmp/clustermap-rgd.state", complete12 + "dist_m=40\ndist_present=1\nend=11\n");
        stepRgd.invoke(gk, new Object[] {new Long(10460L), Boolean.FALSE});
        if (stateCls.getField("rgActiveCalls").getInt(null) != 0) {
            throw new IllegalStateException("State file with end=<seq> not on the last line was accepted");
        }

        /* 2. Complete active state -> StockBridge path */
        String activeRightTurn = complete12;
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn);
        stepRgd.invoke(gk, new Object[] {new Long(10500L), Boolean.FALSE});

        if (stateCls.getField("rgActiveCalls").getInt(null) != 1 || !stateCls.getField("lastRgActiveArg").getBoolean(null)) {
            throw new IllegalStateException("Stock path did not call ClusterService.updateRgActive(true)");
        }
        short[] gotRgi = (short[]) stateCls.getField("lastStockRgi").get(null);
        if (!Arrays.equals(gotRgi, new short[] {13, 192, -1, 64})) {
            throw new IllegalStateException("Stock RGI mismatch: " + Arrays.toString(gotRgi));
        }
        if (!"George Street".equals(stateCls.getField("lastTurnStreet").get(null))
                || !"Pitt Street".equals(stateCls.getField("lastCurrentStreet").get(null))) {
            throw new IllegalStateException("Stock street names not updated");
        }
        if (stateCls.getField("refreshDistCalls").getInt(null) != 1
                || stateCls.getField("lastDestDist").getInt(null) != 3200
                || stateCls.getField("lastRttMs").getLong(null) != 420000L
                || stateCls.getField("travelFlushCalls").getInt(null) != 1) {
            throw new IllegalStateException("Stock distance/travel parameters not updated");
        }
        /* No arrival time from the phone (CarPlay's file has none): the time left, as before. */
        if (stateCls.getField("etaCalls").getInt(null) != 0) {
            throw new IllegalStateException("An arrival time was given though the phone sent none");
        }
        /* rem_sec is the time to the destination, never the time to the turn. */
        Object rie = stateCls.getField("lastRouteInfo").get(null);
        if (!"".equals(rie.getClass().getField("estimatedTimeToManeuver").get(rie))
                || !"".equals(rie.getClass().getField("estimatedTimeToElement").get(rie))) {
            throw new IllegalStateException("Destination time given as the time to the turn");
        }
        Object csNow = stock.loadClass("de.audi.tghu.navi.app.Navigation").getMethod("getInstance", new Class[0])
                .invoke(null, new Object[0]);
        csNow = csNow.getClass().getMethod("getClusterService", new Class[0]).invoke(csNow, new Object[0]);
        Method[] gkMethods = gkCls.getDeclaredMethods();
        for (int i = 0; i < gkMethods.length; i++) {
            if (!"pushKomoRouteInfo".equals(gkMethods[i].getName())) continue;
            gkMethods[i].setAccessible(true);
            /* No turn distance: the element is the destination, so its time belongs there. */
            gkMethods[i].invoke(null, new Object[] {csNow, Boolean.FALSE, new Integer(13), new Integer(192),
                    "", "3.2 km", new Long(420L), Boolean.TRUE, "", ""});
        }
        rie = stateCls.getField("lastRouteInfo").get(null);
        if (!"3.2 km".equals(rie.getClass().getField("distanceToElement").get(rie))
                || !"7".equals(rie.getClass().getField("estimatedTimeToElement").get(rie))
                || !"".equals(rie.getClass().getField("estimatedTimeToManeuver").get(rie))) {
            throw new IllegalStateException("Destination element without its own time");
        }
        if (stateCls.getField("directManeuverCalls").getInt(null) != 0) {
            throw new IllegalStateException("Direct DDP2 path was called while stock path succeeded");
        }
        Class drcCls = stock.loadClass("de.audi.tghu.navi.app.command.DSIResponseContainer");
        Object drc = drcCls.getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
        Object dtnm = drcCls.getField("lastDtnm").get(drc);
        if (dtnm.getClass().getField("showBargraph").getBoolean(dtnm)
                || dtnm.getClass().getField("distance").getInt(dtnm) != 250) {
            throw new IllegalStateException("Bar shown at 250 m");
        }
        writeFile("/tmp/clustermap-rgd.state",
                complete12.replace("seq=12", "seq=120").replace("end=12", "end=120").replace("dist_m=250", "dist_m=150"));
        stepRgd.invoke(gk, new Object[] {new Long(10600L), Boolean.FALSE});
        dtnm = drcCls.getField("lastDtnm").get(drc);
        if (!dtnm.getClass().getField("showBargraph").getBoolean(dtnm)
                || dtnm.getClass().getField("bargraph").getInt(dtnm) != 150) {
            throw new IllegalStateException("Bar at 150 m expected 150, got "
                    + dtnm.getClass().getField("bargraph").getInt(dtnm));
        }

        /* 3. Native nav clears ClusterService.rgActive -> GfxKeep re-asserts it */
        csRgField.setBoolean(cs, false);
        stepRgd.invoke(gk, new Object[] {new Long(11000L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs) || stateCls.getField("rgActiveCalls").getInt(null) != 2) {
            throw new IllegalStateException("GfxKeep failed to re-assert ClusterService.rgActive");
        }

        /* 4. Reroute hold: route_state 5 -> 0 must hold well past 800 ms without stopping */
        writeFile("/tmp/clustermap-rgd.state",
                "seq=13\nactive=1\nroute_state=5\nprev_route_state=1\nsource_support=1\nmaneuver_type=-1\nend=13\n");
        stepRgd.invoke(gk, new Object[] {new Long(12000L), Boolean.FALSE});
        writeFile("/tmp/clustermap-rgd.state",
                "seq=14\nactive=0\nroute_state=0\nprev_route_state=5\nsource_support=1\nend=14\n");
        stepRgd.invoke(gk, new Object[] {new Long(12500L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(17500L), Boolean.FALSE}); /* +5000 ms later */
        if (!csRgField.getBoolean(cs) || !stateCls.getField("lastRgActiveArg").getBoolean(null)) {
            throw new IllegalStateException("Reroute hold failed: HUD cleared during route_state=0 after 5");
        }
        /* Resume active route */
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=15").replace("end=12", "end=15"));
        stepRgd.invoke(gk, new Object[] {new Long(18000L), Boolean.FALSE});

        /* 5. Normal route_state=0 (prev=1): held at +400 ms, cleared after >=800 ms */
        writeFile("/tmp/clustermap-rgd.state",
                "seq=16\nactive=0\nroute_state=0\nprev_route_state=1\nsource_support=1\nend=16\n");
        stepRgd.invoke(gk, new Object[] {new Long(19000L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(19400L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("800ms zero grace cleared too early at 400ms");
        }
        stepRgd.invoke(gk, new Object[] {new Long(19900L), Boolean.FALSE});
        if (csRgField.getBoolean(cs) || stateCls.getField("lastRgActiveArg").getBoolean(null)) {
            throw new IllegalStateException("Normal route_state=0 did not clear after 800ms grace");
        }

        /* 6. Frame 5 not taken (req5=0) for >=3000 ms: by default the reader
         *    stays on the stock path and only logs it; it writes the HUD frame
         *    itself only with CLUSTERMAP_RGD_PATH=direct. */
        stateCls.getField("simulateConfirmFrame5").setBoolean(null, false);
        stateCls.getField("frame5Req").setInt(null, 0);
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=17").replace("end=12", "end=17"));
        stepRgd.invoke(gk, new Object[] {new Long(30000L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(33200L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(36000L), Boolean.FALSE});
        if (stateCls.getField("directManeuverCalls").getInt(null) != 0) {
            throw new IllegalStateException("Wrote the HUD frame directly without CLUSTERMAP_RGD_PATH=direct");
        }
        if (readLog().indexOf("RGD stock path: Frame 5 not active after") < 0) {
            throw new IllegalStateException("Frame 5 not taken, but not logged:\n" + readLog());
        }

        /* End Step 6 session, then the same drive with CLUSTERMAP_RGD_PATH=direct */
        /* The phone's arrival time goes to the car's own arrival call: 944 minutes = 15:44. */
        String withArrival = activeRightTurn.replace("rem_present=1\n", "rem_present=1\narrive_min=944\narrive_present=1\n");
        writeFile("/tmp/clustermap-rgd.state", withArrival.replace("seq=12", "seq=170").replace("end=12", "end=170"));
        stepRgd.invoke(gk, new Object[] {new Long(36100L), Boolean.FALSE});
        if (!stateCls.getField("lastEtaValid").getBoolean(null)
                || stateCls.getField("lastEtaMs").getLong(null) != 944L * 60000L
                || !"arrival".equals(stateCls.getField("lastTimeKind").get(null))) {
            throw new IllegalStateException("Arrival time 15:44 not given to the car: "
                    + stateCls.getField("lastTimeKind").get(null) + " " + stateCls.getField("lastEtaMs").getLong(null));
        }
        /* The car shows it in the NAV tab only while its own navigation guides, so the reader does. */
        tab(stateCls, "<120>15:44", "with an arrival time");
        /* Only the arrival changes (same seq): it still goes out. */
        writeFile("/tmp/clustermap-rgd.state", withArrival.replace("arrive_min=944", "arrive_min=945")
                .replace("seq=12", "seq=170").replace("end=12", "end=170"));
        stepRgd.invoke(gk, new Object[] {new Long(36200L), Boolean.FALSE});
        if (stateCls.getField("lastEtaMs").getLong(null) != 945L * 60000L) {
            throw new IllegalStateException("A new arrival time was not passed on");
        }
        tab(stateCls, "<120>15:45", "with a new arrival time");
        /* An arrival out of a day's range is none; the old one is taken back, then the time left. */
        writeFile("/tmp/clustermap-rgd.state", withArrival.replace("arrive_min=944", "arrive_min=1440")
                .replace("seq=12", "seq=171").replace("end=12", "end=171"));
        stepRgd.invoke(gk, new Object[] {new Long(36300L), Boolean.FALSE});
        if (stateCls.getField("lastEtaValid").getBoolean(null)
                || !"left".equals(stateCls.getField("lastTimeKind").get(null))) {
            throw new IllegalStateException("An arrival time that is gone stayed in the cockpit");
        }
        tab(stateCls, "<121>NAV", "after the arrival time went");
        writeFile("/tmp/clustermap-rgd.state", withArrival.replace("seq=12", "seq=172").replace("end=12", "end=172"));
        stepRgd.invoke(gk, new Object[] {new Long(36400L), Boolean.FALSE});
        if (!stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("The arrival time did not come back");
        }
        tab(stateCls, "<120>15:44", "when the arrival time came back");
        /* A 12-hour clock: the car's own a.m. (14) and p.m. (15) signs. */
        stateCls.getField("timeFormat").setInt(null, 11);
        int[] mins = {5, 944, 725};
        String[] want = {"<120>12:05<14>", "<120>3:44<15>", "<120>12:05<15>"};
        for (int i = 0; i < mins.length; i++) {
            writeFile("/tmp/clustermap-rgd.state", withArrival.replace("arrive_min=944", "arrive_min=" + mins[i])
                    .replace("seq=12", "seq=" + (173 + i)).replace("end=12", "end=" + (173 + i)));
            stepRgd.invoke(gk, new Object[] {new Long(36500L + i * 50L), Boolean.FALSE});
            tab(stateCls, want[i], "on a 12-hour clock");
        }
        stateCls.getField("timeFormat").setInt(null, 10);
        /* The car's own navigation has its arrival time there: that one stays. */
        stateCls.getField("ownNavTab").set(null, "<120>18:00");
        stateCls.getField("sentNavTab").set(null, "<120>18:00");
        writeFile("/tmp/clustermap-rgd.state", withArrival.replace("seq=12", "seq=176").replace("end=12", "end=176"));
        stepRgd.invoke(gk, new Object[] {new Long(36700L), Boolean.FALSE});
        if (!"<120>18:00".equals(stateCls.getField("sentNavTab").get(null))) {
            throw new IllegalStateException("Wrote over the arrival time of the car's own navigation");
        }
        stateCls.getField("ownNavTab").set(null, "<121>NAV");
        /* It ends: the phone's comes with the next refresh. */
        writeFile("/tmp/clustermap-rgd.state", withArrival.replace("seq=12", "seq=177").replace("end=12", "end=177"));
        stepRgd.invoke(gk, new Object[] {new Long(39300L), Boolean.FALSE});
        tab(stateCls, "<120>15:44", "after the car's own route");
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(39350L), Boolean.FALSE});
        if (stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("The arrival time stayed after the route ended");
        }
        tab(stateCls, "<121>NAV", "after the route ended");
        /* Without an arrival time the tab is left alone. */
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=178").replace("end=12", "end=178"));
        stepRgd.invoke(gk, new Object[] {new Long(39400L), Boolean.FALSE});
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(39450L), Boolean.FALSE});
        if (stateCls.getField("navTabUpdates").getInt(null) != 0) {
            throw new IllegalStateException("Touched the NAV tab on a route without an arrival time");
        }

        /* 6b. The car redraws whatever it is given, changed or not, so only what changed
         *     goes out. Waze sends a new time left every second: the arrow, the bar and
         *     the flag must not blink with it. */
        String drive = withArrival.replace("seq=12", "seq=@").replace("end=12", "end=@");
        int n = 200;
        writeFile("/tmp/clustermap-rgd.state", drive.replace("@", "" + n));
        stepRgd.invoke(gk, new Object[] {new Long(40000L), Boolean.FALSE});
        tab(stateCls, "<120>15:44", "at the start of a drive");
        zero(stateCls);
        for (int i = 1; i <= 4; i++) {
            writeFile("/tmp/clustermap-rgd.state", drive.replace("@", "" + ++n).replace("rem_sec=420", "rem_sec=" + (420 - i)));
            stepRgd.invoke(gk, new Object[] {new Long(40000L + i * 500L), Boolean.FALSE});
        }
        same(stateCls, "rgiCalls", 0, "while only the time left changed");
        same(stateCls, "refreshDistCalls", 0, "while only the time left changed");
        same(stateCls, "navTabUpdates", 0, "while only the time left changed");
        same(stateCls, "etaCalls", 0, "while only the time left changed");
        /* What the car may have drawn over comes back: the turn as before, the tab once
         * more after a change and then every 10 s. */
        stepRgd.invoke(gk, new Object[] {new Long(42600L), Boolean.FALSE});
        same(stateCls, "rgiCalls", 1, "after 2.5 s");
        same(stateCls, "navTabUpdates", 1, "after 2.5 s");
        writeFile("/tmp/clustermap-rgd.state", drive.replace("@", "" + ++n).replace("dist_m=250", "dist_m=240"));
        stepRgd.invoke(gk, new Object[] {new Long(43000L), Boolean.FALSE});
        same(stateCls, "rgiCalls", 1, "with a new distance to the same turn");
        same(stateCls, "refreshDistCalls", 2, "with a new distance to the same turn");
        writeFile("/tmp/clustermap-rgd.state", drive.replace("@", "" + ++n).replace("dist_m=250", "dist_m=240")
                .replace("maneuver_type=2", "maneuver_type=1"));
        stepRgd.invoke(gk, new Object[] {new Long(43500L), Boolean.FALSE});
        same(stateCls, "rgiCalls", 2, "with another turn");
        stepRgd.invoke(gk, new Object[] {new Long(43900L), Boolean.FALSE});
        same(stateCls, "navTabUpdates", 1, "with another turn");
        String left = drive.replace("dist_m=250", "dist_m=240").replace("maneuver_type=2", "maneuver_type=1");
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n).replace("arrive_min=944", "arrive_min=945"));
        stepRgd.invoke(gk, new Object[] {new Long(44000L), Boolean.FALSE});
        tab(stateCls, "<120>15:45", "with a later arrival");
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n).replace("arrive_min=944", "arrive_min=945")
                .replace("dest_dist_m=3200", "dest_dist_m=3100"));
        stepRgd.invoke(gk, new Object[] {new Long(44500L), Boolean.FALSE});
        same(stateCls, "lastDestDist", 3100, "with a new distance to the destination");
        same(stateCls, "rgiCalls", 2, "with only the trip changed");
        same(stateCls, "refreshDistCalls", 3, "with only the trip changed");
        stateCls.getField("sentNavTab").set(null, "<121>NAV");
        stateCls.getField("navTabUpdates").setInt(null, 0);
        stepRgd.invoke(gk, new Object[] {new Long(54600L), Boolean.FALSE});
        tab(stateCls, "<120>15:45", "10 s after the car redrew it");
        /* No arrival time: the time left goes out when its minute changes. */
        String noArrival = left.replace("arrive_min=944\narrive_present=1\n", "");
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n).replace("rem_sec=420", "rem_sec=479"));
        stepRgd.invoke(gk, new Object[] {new Long(55000L), Boolean.FALSE});
        zero(stateCls);
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n).replace("rem_sec=420", "rem_sec=421"));
        stepRgd.invoke(gk, new Object[] {new Long(55500L), Boolean.FALSE});
        same(stateCls, "travelFlushCalls", 0, "in the same minute");
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n).replace("rem_sec=420", "rem_sec=300"));
        stepRgd.invoke(gk, new Object[] {new Long(56000L), Boolean.FALSE});
        same(stateCls, "rgiCalls", 0, "with a new time left");
        if (stateCls.getField("lastRttMs").getLong(null) != 300000L) {
            throw new IllegalStateException("A new time left was not passed on");
        }

        /* 6c. The car refused an arrival time, or taking it back: tried again with the next
         *     refresh, and the time left does not wait for it. */
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(56500L), Boolean.FALSE});
        stateCls.getField("failEta").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n).replace("arrive_min=944", "arrive_min=945"));
        stepRgd.invoke(gk, new Object[] {new Long(56600L), Boolean.FALSE});
        stateCls.getField("failEta").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(57200L), Boolean.FALSE});
        if (stateCls.getField("lastEtaMs").getLong(null) != 945L * 60000L) {
            throw new IllegalStateException("A refused arrival time was not given again");
        }
        stateCls.getField("failEta").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(57300L), Boolean.FALSE});
        if (stateCls.getField("lastRttMs").getLong(null) != 420000L) {
            throw new IllegalStateException("The time left waited for the arrival time");
        }
        stateCls.getField("failEta").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(59800L), Boolean.FALSE});
        if (stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("The arrival time stayed after a failed call");
        }

        /* 6d. The route ends while the car's cluster service is away, or while the tab
         *     cannot be written: cleared once it is back, also with the reader disabled. */
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(62000L), Boolean.FALSE});
        tab(stateCls, "<120>15:44", "before the service went away");
        stateCls.getField("noCluster").setBoolean(null, true);
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(62500L), Boolean.FALSE});
        stateCls.getField("noCluster").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(63000L), Boolean.FALSE});
        tab(stateCls, "<121>NAV", "after the service came back");
        if (csRgField.getBoolean(cs) || stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("The ended route stayed after the service came back");
        }
        if (stateCls.getField("lastRouteInfo").get(null) != null) {
            throw new IllegalStateException("The ended route's turn info stayed");
        }
        int cleared = stateCls.getField("rgActiveCalls").getInt(null);
        stepRgd.invoke(gk, new Object[] {new Long(63500L), Boolean.FALSE});
        same(stateCls, "rgActiveCalls", cleared, "once the route is cleared");
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(64000L), Boolean.FALSE});
        tab(stateCls, "<120>15:44", "before the tab failed");
        stateCls.getField("failTab").setBoolean(null, true);
        stepRgd.invoke(gk, new Object[] {new Long(64500L), Boolean.TRUE});
        cleared = stateCls.getField("rgActiveCalls").getInt(null);
        stateCls.getField("failTab").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(65000L), Boolean.TRUE});
        tab(stateCls, "<121>NAV", "after the tab worked again");
        /* The car's own route may be on by now: only the tab is done again. */
        same(stateCls, "rgActiveCalls", cleared, "when only the tab was left");

        /* The tab took the text, the redraw failed, and the route ended: still taken back. */
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stateCls.getField("failFrame").setBoolean(null, true);
        stepRgd.invoke(gk, new Object[] {new Long(65200L), Boolean.FALSE});
        stateCls.getField("failFrame").setBoolean(null, false);
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(65300L), Boolean.FALSE});
        tab(stateCls, "<121>NAV", "after a failed redraw");
        /* The car's own route started before the service came back: nothing of it is cleared. */
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(65400L), Boolean.FALSE});
        stateCls.getField("noCluster").setBoolean(null, true);
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(65500L), Boolean.FALSE});
        stateCls.getField("noCluster").setBoolean(null, false);
        stateCls.getField("ownNavTab").set(null, "<120>18:00");
        csRgField.setBoolean(cs, true);
        stateCls.getField("lastEtaValid").setBoolean(null, true);
        stepRgd.invoke(gk, new Object[] {new Long(65600L), Boolean.FALSE});
        stateCls.getField("ownNavTab").set(null, "<121>NAV");
        stepRgd.invoke(gk, new Object[] {new Long(65700L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs) || !stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("A late clean-up hit the car's own route");
        }
        csRgField.setBoolean(cs, false);
        stateCls.getField("lastEtaValid").setBoolean(null, false);

        /* 6e. The writer died in the middle of a write: a torn file is skipped, but not for ever. */
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(66000L), Boolean.FALSE});
        tab(stateCls, "<120>15:44", "before the torn file");
        long at = 66000L;
        for (int i = 0; i < 350; i++) {
            writeFile("/tmp/clustermap-rgd.state", i % 2 == 0 ? "" : "seq=9\nactive=1\n");
            stepRgd.invoke(gk, new Object[] {new Long(at += 500L), Boolean.FALSE});
        }
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("A torn file ended the route before 3 min");
        }
        for (int i = 0; i < 12; i++) {
            stepRgd.invoke(gk, new Object[] {new Long(at += 500L), Boolean.FALSE});
        }
        if (csRgField.getBoolean(cs)) {
            throw new IllegalStateException("A file that stays torn kept the route on");
        }
        tab(stateCls, "<121>NAV", "after 3 min of a torn file");
        new File("/tmp/clustermap-rgd.state").delete();
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\nCLUSTERMAP_RGD_PATH=direct\n");
        refreshCfg.invoke(gk, new Object[] {new Long(38000L), Boolean.TRUE});
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=19").replace("end=12", "end=19"));
        stepRgd.invoke(gk, new Object[] {new Long(38000L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(38500L), Boolean.FALSE});
        if (stateCls.getField("directManeuverCalls").getInt(null) == 0
                || stateCls.getField("directFrame5Req").getInt(null) != 1) {
            throw new IllegalStateException("CLUSTERMAP_RGD_PATH=direct did not write the HUD frame");
        }
        /* Only the distance to the destination changes, then goes: the HUD text follows,
         * the arrow and the bar are left alone. */
        int arrows = stateCls.getField("directManeuverCalls").getInt(null);
        int bars = stateCls.getField("directBarCalls").getInt(null);
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=20").replace("end=12", "end=20")
                .replace("dest_dist_m=3200", "dest_dist_m=3100"));
        stepRgd.invoke(gk, new Object[] {new Long(38600L), Boolean.FALSE});
        if (((String) stateCls.getField("lastDirectCell0").get(null)).indexOf("3.1 km") < 0) {
            throw new IllegalStateException("Direct HUD kept the old destination distance: "
                    + stateCls.getField("lastDirectCell0").get(null));
        }
        same(stateCls, "directManeuverCalls", arrows, "with only the destination changed");
        same(stateCls, "directBarCalls", bars, "with only the destination changed");
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=21").replace("end=12", "end=21")
                .replace("dest_dist_m=3200\ndest_dist_present=1\n", ""));
        stepRgd.invoke(gk, new Object[] {new Long(38700L), Boolean.FALSE});
        if (((String) stateCls.getField("lastDirectCell0").get(null)).indexOf("km") >= 0) {
            throw new IllegalStateException("Direct HUD kept a destination distance that is gone");
        }
        new File("/tmp/clustermap-rgd.state").delete();
        stateCls.getField("noDsi").setBoolean(null, true);
        stepRgd.invoke(gk, new Object[] {new Long(39000L), Boolean.FALSE});
        stateCls.getField("noDsi").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(39050L), Boolean.FALSE});
        same(stateCls, "directFrame5Req", 0, "after the controller came back");

        /* 6f. The path is switched during a route: stock's arrival time is taken back, the
         *     direct one goes out and goes again, and none of it is left after the way back. */
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\n");
        refreshCfg.invoke(gk, new Object[] {new Long(39100L), Boolean.TRUE});
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(39100L), Boolean.FALSE});
        if (!stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("No arrival time on the stock path");
        }
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\nCLUSTERMAP_RGD_PATH=direct\n");
        refreshCfg.invoke(gk, new Object[] {new Long(39200L), Boolean.TRUE});
        stepRgd.invoke(gk, new Object[] {new Long(39200L), Boolean.FALSE});
        if (stateCls.getField("lastEtaValid").getBoolean(null)
                || !"15:44".equals(stateCls.getField("komoEta").get(null))) {
            throw new IllegalStateException("Arrival after the switch to direct: stock "
                    + stateCls.getField("lastEtaValid").getBoolean(null) + ", direct " + stateCls.getField("komoEta").get(null));
        }
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(39300L), Boolean.FALSE});
        if (!"none".equals(stateCls.getField("komoEta").get(null))) {
            throw new IllegalStateException("Direct path kept an arrival time that is gone");
        }
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\n");
        refreshCfg.invoke(gk, new Object[] {new Long(39400L), Boolean.TRUE});
        stepRgd.invoke(gk, new Object[] {new Long(39400L), Boolean.FALSE});
        if (stateCls.getField("lastEtaValid").getBoolean(null)) {
            throw new IllegalStateException("Stock's old arrival time came back with the path");
        }
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(39450L), Boolean.FALSE});
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\n");
        refreshCfg.invoke(gk, new Object[] {new Long(39500L), Boolean.TRUE});
        cfgRead.setLong(gk, 0L);

        /* 6g. An arrival time refused twice, the same one the car had before: still given. */
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(100000L), Boolean.FALSE});
        stateCls.getField("failEta").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(100100L), Boolean.FALSE});
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(100200L), Boolean.FALSE});
        stateCls.getField("failEta").setBoolean(null, false);
        zero(stateCls);
        stepRgd.invoke(gk, new Object[] {new Long(102600L), Boolean.FALSE});
        same(stateCls, "etaCalls", 1, "after it was refused twice");
        /* A tab that cannot be written is tried with each refresh, not with each poll. */
        stateCls.getField("failTab").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n).replace("arrive_min=944", "arrive_min=945"));
        stepRgd.invoke(gk, new Object[] {new Long(102700L), Boolean.FALSE});
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(102800L), Boolean.FALSE});
        stateCls.getField("tabTries").setInt(null, 0);
        for (int i = 1; i <= 3; i++) {
            stepRgd.invoke(gk, new Object[] {new Long(102800L + i * 500L), Boolean.FALSE});
        }
        same(stateCls, "tabTries", 0, "between two refreshes, taking it out");
        stepRgd.invoke(gk, new Object[] {new Long(105200L), Boolean.FALSE});
        same(stateCls, "tabTries", 1, "with the refresh, taking it out");
        stateCls.getField("failTab").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(107800L), Boolean.FALSE});
        tab(stateCls, "<121>NAV", "once the tab worked again");
        stateCls.getField("failTab").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(107900L), Boolean.FALSE});
        stateCls.getField("tabTries").setInt(null, 0);
        for (int i = 1; i <= 3; i++) {
            stepRgd.invoke(gk, new Object[] {new Long(107900L + i * 500L), Boolean.FALSE});
        }
        same(stateCls, "tabTries", 0, "between two refreshes, putting it in");
        stateCls.getField("failTab").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(110400L), Boolean.FALSE});
        tab(stateCls, "<120>15:44", "once the tab worked again");
        /* The car's own route starts just before the phone's ends: its arrival time stays. */
        stateCls.getField("ownNavTab").set(null, "<120>18:00");
        zero(stateCls);
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(110500L), Boolean.FALSE});
        same(stateCls, "etaCalls", 0, "with the car's own arrival time in the cockpit");
        stateCls.getField("ownNavTab").set(null, "<121>NAV");
        stateCls.getField("lastEtaValid").setBoolean(null, false);

        /* 6h. Direct path: a new distance to the destination that could not be written goes
         *     out later, without the arrow; an arrival time that could not be taken back is
         *     still known at the route's end. */
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\nCLUSTERMAP_RGD_PATH=direct\n");
        refreshCfg.invoke(gk, new Object[] {new Long(120000L), Boolean.TRUE});
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(120000L), Boolean.FALSE});
        arrows = stateCls.getField("directManeuverCalls").getInt(null);
        stateCls.getField("noDsi").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", left.replace("@", "" + ++n).replace("dest_dist_m=3200", "dest_dist_m=3100"));
        stepRgd.invoke(gk, new Object[] {new Long(120100L), Boolean.FALSE});
        stateCls.getField("noDsi").setBoolean(null, false);
        stepRgd.invoke(gk, new Object[] {new Long(122600L), Boolean.FALSE});
        if (((String) stateCls.getField("lastDirectCell0").get(null)).indexOf("3.1 km") < 0) {
            throw new IllegalStateException("Direct HUD never got the new destination distance: "
                    + stateCls.getField("lastDirectCell0").get(null));
        }
        same(stateCls, "directManeuverCalls", arrows, "with only the destination given again");
        stateCls.getField("noKomo").setBoolean(null, true);
        writeFile("/tmp/clustermap-rgd.state", noArrival.replace("@", "" + ++n));
        stepRgd.invoke(gk, new Object[] {new Long(122700L), Boolean.FALSE});
        stateCls.getField("noKomo").setBoolean(null, false);
        zero(stateCls);
        new File("/tmp/clustermap-rgd.state").delete();
        stepRgd.invoke(gk, new Object[] {new Long(122800L), Boolean.FALSE});
        same(stateCls, "etaCalls", 1, "at the end of a direct route that kept its arrival time");
        writeFile("/tmp/gal_dualscreen.conf", "GAL_NAV_RGD_STATE=1\n");
        refreshCfg.invoke(gk, new Object[] {new Long(122900L), Boolean.TRUE});
        cfgRead.setLong(gk, 0L);

        /* 7. Mid-route USB cable yank + Android Auto 1-hour highway silence (no CarPlay files):
         *    While writer pid=4242 is alive in /proc, HUD stays active even 1 hour past lastModified;
         *    when pid=4242 exits on unplug, HUD clears on the next 500 ms poll. */
        new File("/tmp/carplay_cluster.pid").delete();
        new File("/tmp/mibr-carplay111.state").delete();
        stateCls.getField("simulateConfirmFrame5").setBoolean(null, true);
        Field procRootField = gkCls.getDeclaredField("procRoot");
        procRootField.setAccessible(true);
        File fakeProc = new File(args[0], "fakeproc");
        File pidEntry = new File(fakeProc, "4242");
        pidEntry.mkdirs();
        procRootField.set(null, fakeProc.getAbsolutePath());

        writeFile("/tmp/clustermap-rgd.state",
                "writer=android_auto\npid=4242\n" + activeRightTurn.replace("seq=12", "seq=18").replace("end=12", "end=18"));
        long startWall = new File("/tmp/clustermap-rgd.state").lastModified();
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 500L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Route with live pid=4242 did not start");
        }
        /* +1 hour (3,600,000 ms >> RGD_STALE_MS=180,000 ms) on highway with zero rewrites */
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3600000L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("HUD timed out on long highway while writer pid=4242 was still alive");
        }
        /* Simulate gal/mm-ipod PID 4242 killed on cable pull (state file untouched with active=1) */
        pidEntry.delete();
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3600500L), Boolean.FALSE}); /* +500 ms */
        if (csRgField.getBoolean(cs)) {
            throw new IllegalStateException("HUD stayed active after writer PID 4242 exited");
        }
        /* Orphaned active=1 file from dead PID must NOT re-activate HUD on subsequent polls */
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3601000L), Boolean.FALSE});
        if (csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Dead PID's orphaned active=1 file re-activated HUD");
        }
        procRootField.set(null, "/proc");

        /* 8. Mid-route dio_manager supervisor exit (/tmp/carplay_cluster.pid removed) clears immediately */
        new FileOutputStream("/tmp/carplay_cluster.pid").close();
        writeFile("/tmp/mibr-carplay111.state", "streaming\n");
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=19").replace("end=12", "end=19"));
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3700000L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Route seq=19 did not start");
        }
        new File("/tmp/carplay_cluster.pid").delete();
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3700500L), Boolean.FALSE}); /* +500 ms */
        if (csRgField.getBoolean(cs)) {
            throw new IllegalStateException("HUD stayed active after carplay_cluster.pid disappeared");
        }

        /* 8b. The Android Auto writer sends no pid= (gal outlives a session, so a
         *     live gal pid would keep the last arrow after the phone is gone).
         *     With no CarPlay session, an unchanged file is kept for
         *     RGD_STALE_MS (3 min) and then cleared; the phone also goes quiet
         *     while the car stands still, and the next write brings it back. */
        new File("/tmp/mibr-carplay111.state").delete();
        writeFile("/tmp/clustermap-rgd.state",
                "writer=android_auto\n" + activeRightTurn.replace("seq=12", "seq=21").replace("end=12", "end=21"));
        long aaWall = new File("/tmp/clustermap-rgd.state").lastModified();
        stepRgd.invoke(gk, new Object[] {new Long(aaWall + 500L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(aaWall + 170000L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Android Auto route without pid= cleared before 3 min");
        }
        stepRgd.invoke(gk, new Object[] {new Long(aaWall + 181000L), Boolean.FALSE});
        if (csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Android Auto route without pid= kept after 3 min unchanged");
        }
        writeFile("/tmp/clustermap-rgd.state",
                "writer=android_auto\n" + activeRightTurn.replace("seq=12", "seq=22").replace("end=12", "end=22"));
        long aaWall2 = new File("/tmp/clustermap-rgd.state").lastModified();
        stepRgd.invoke(gk, new Object[] {new Long(aaWall2 + 500L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Android Auto route did not come back on the next write");
        }
        writeFile("/tmp/mibr-carplay111.state", "streaming\n");

        /* 9. GAL_NAV_RGD_STATE taken out of the config: the next read clears the
         *    HUD, and an active file no longer starts it. */
        new FileOutputStream("/tmp/carplay_cluster.pid").close();
        writeFile("/tmp/clustermap-rgd.state", activeRightTurn.replace("seq=12", "seq=20").replace("end=12", "end=20"));
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3800000L), Boolean.FALSE});
        if (!csRgField.getBoolean(cs)) {
            throw new IllegalStateException("Route seq=20 did not start");
        }
        new File("/tmp/gal_dualscreen.conf").delete();
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3820000L), Boolean.FALSE});
        stepRgd.invoke(gk, new Object[] {new Long(startWall + 3820500L), Boolean.FALSE});
        if (csRgField.getBoolean(cs)) {
            throw new IllegalStateException("HUD stayed active after GAL_NAV_RGD_STATE was removed");
        }

        String logText = readLog();
        if (logText.indexOf("RGD stock re-assert") < 0
                || logText.indexOf("RGD reroute hold") < 0
                || logText.indexOf("the car's own navigation is guiding too") < 0
                || logText.indexOf("writer pid 4242 exited") < 0
                || logText.indexOf("supervisor exited") < 0) {
            throw new IllegalStateException("Expected diagnostic log entries missing:\n" + logText);
        }

        /* Logs get attached to public issues. */
        if (logText.indexOf("George Street") >= 0 || logText.indexOf("Pitt Street") >= 0) {
            throw new IllegalStateException("A road name is in the log");
        }

        System.out.println("GFXKEEP_RGD_STOCK_AND_DIRECT_OK");
    }
}
EOF
javac -nowarn -d "$T/rgdrun" "$T/rgdrun/RunRgdTest.java"
java -cp "$T/rgdrun" RunRgdTest "$T/stockfakes" "$ROOT/build/ClusterMapGfxKeep.jar"
