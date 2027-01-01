package local.clustermap;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.lang.reflect.Array;
import java.lang.reflect.Field;
import java.lang.reflect.Method;

/**
 * mib-cluster-map:
 *  1. Put the AU57x (A6/A7/RS7 C7.5, MOST) cockpit in its MAP view while the
 *     CarPlay map is on it, whatever view it was in, and restore the previous
 *     view 4 s after CarPlay map streaming stops.
 *  2. Bridge CarPlay iAP2 route guidance (/tmp/clustermap-rgd.state, written
 *     by our ipod-drvr-iap2.so proxy) onto the AU57x ClusterService, KOMO
 *     (DSIKOMOView.setRouteInfoElement), and DDP2 HUD / cluster element bank
 *     (CombiElementBankDDP2 + CommandTypeInitialisationHUD frame 5 RGI_EXT),
 *     while keeping the cluster in VIEWMODE_MAP (2).
 *  3. When CarPlay route guidance is idle and a native Audi route is active,
 *     log any observed native short[] rgiString once per change to
 *     /tmp/clustermap-gfxstate.log for diagnostic verification.
 *
 * Each part is off unless gal_dualscreen.conf turns it on: 1 with
 * CLUSTERMAP_CARPLAY_GFX_KEEP=1, 2 and 3 with GAL_NAV_RGD_STATE=1 (the Android
 * Auto source, written by the gal hook). The installer loads this jar for
 * either, so neither may switch the other on. Every step goes to
 * /tmp/clustermap-gfxstate.log (capped at LOG_MAX). touch
 * /tmp/clustermap-gfxkeep-off stops all of it until the next boot. Stock
 * classes are reached by reflection only (as WheelZoom), Java 1.2 library only.
 */
public final class GfxKeep implements Runnable {
    private static final String STATE = "/tmp/mibr-carplay111.state";
    private static final String SUPERVISOR = "/tmp/carplay_cluster.pid";
    private static final String RGD_STATE = "/tmp/clustermap-rgd.state";
    private static final String RGD_OFF = "/tmp/clustermap-rgd.disabled";
    private static final String OFF = "/tmp/clustermap-gfxkeep-off";
    private static final String LOG = "/tmp/clustermap-gfxstate.log";
    private static final String[] CONF_PATHS = new String[] {
        "/tmp/gal_dualscreen.conf",
        "/fs/sda0/gal_dualscreen.conf",
        "/fs/sdb0/gal_dualscreen.conf",
        "/mnt/app/eso/lib/gal_dualscreen/gal_dualscreen.conf"
    };
    private static final int LOG_MAX = 65536;
    private static final long CONF_MAX = 1048576L;
    private static final long GRACE_MS = 20000L;
    private static final long RESTORE_AFTER_MS = 4000L;
    private static final long REFORCE_EVERY_MS = 3000L;
    private static final long RGD_REFRESH_MS = 2500L;
    private static final long RGD_TAB_REFRESH_MS = 10000L;
    private static final int RGD_TORN_POLLS = 360;   /* 3 min of 500 ms polls */
    private static final int RGD_CLEAR_TRIES = 120;
    private static final long RGD_STALE_MS = 180000L;
    private static final long RGD_ZERO_GRACE_MS = 800L;
    private static final long RGD_STOCK_VERIFY_MS = 3000L;
    private static final int REFORCE_MAX = 30;
    private static final int MAP = 2;

    private static final Object LOCK = new Object();
    static String procRoot = "/proc";
    private static boolean announced;
    private static Thread worker;
    /* CLUSTERMAP_CARPLAY_GFX_KEEP=1, read by the worker; filter() only reads it. */
    private static volatile boolean cfgGfxKeep;

    private boolean forcing;
    private int previous = -1;
    private long lastForce;
    private long offSince;
    private int reforces;

    /* Route guidance bridge state */
    private boolean rgdActive;
    private boolean rgdUsingStockPath = true;
    private boolean stockFrame5Verified;
    private boolean stockFrame5MissLogged;
    private boolean cfgForceDirectPath;
    private boolean cfgSideStreetsEnabled = true;
    private boolean cfgRgdEnabled;
    private long lastConfigReadMs;
    private long rgdSessionStartMs;
    private int lastActiveRouteState;
    private long rgdZeroSince;
    private boolean rgdRerouteHeld;
    private boolean sawCarplayCockpitDuringRgd;
    private boolean sawSupervisorDuringRgd;
    private boolean sawDsiCarplayDuringRgd;
    private long lastIncompleteStateLog;
    private int lastMainElem = -1;
    private int lastDir = -1;
    private int lastDistM = -1;
    private int lastBar = -2;
    private int lastDestDistM = -1;
    private long lastRemMin = -1L;
    private int lastArriveMin = -1;
    private boolean arrivalInTab;
    private boolean arrivalTabFailed;
    private boolean arrivalTabAgain;
    private long lastArrivalTab;
    private boolean ownRouteLogged;
    /* Given to the car and not taken back yet. */
    private int stockArrival = -1;
    private boolean arrivalRefused;
    private int hudPending; /* direct path, not written yet: 1 = texts, 2 = arrow and bar too */
    private boolean directArrivalSet;
    private boolean stopPending;
    private boolean stopWasStock;
    private int clearTries;
    private int rgdTornPolls;
    private String lastTurnStreet = "";
    private String lastCurrentStreet = "";
    private String lastExitInfo = "";
    private String lastRgiStr = "";
    private long lastRgdPush;
    private long lastRgdDiagLog;
    private String lastNativeRgi = "";

    private GfxKeep() {
    }

    /* Called for every GfxState report (UpdateGfxState); the first call, at
     * start-up, also starts the view thread. */
    public static int filter(int state) {
        try {
            startWorker();
            String why = null;
            if (state == 0 && cfgGfxKeep && !new File(OFF).exists()) {
                if (carplayOnCockpit()) {
                    why = "CarPlay map on the cockpit";
                } else if (stateChangedRecently()) {
                    why = "CarPlay map changed in the last 20 s";
                }
            }
            StringBuffer s = new StringBuffer(96);
            s.append(System.currentTimeMillis()).append(" cockpit graphics state=").append(state);
            if (why != null) {
                s.append(" -> passed on as 1 (").append(why).append(')');
            }
            logText(s.toString());
            return why != null ? 1 : state;
        } catch (Throwable t) {
            return state;
        }
    }

    private static void startWorker() {
        synchronized (LOCK) {
            if (worker != null) {
                return;
            }
            worker = new Thread(new GfxKeep(), "ClusterMapGfxKeep");
            worker.setDaemon(true);
            worker.setPriority(Thread.MIN_PRIORITY);
            worker.start();
        }
    }

    public void run() {
        try {
            Thread.sleep(5000L);
        } catch (Throwable ignored) {
        }
        logText(new StringBuffer(160).append(System.currentTimeMillis())
                .append(" cockpit map guard running (mib-cluster-map): cluster variant=")
                .append(sysConst(67)).append(" (1 = MOST), cluster map=").append(sysConst(105))
                .append(", view=").append(viewName(getView())).toString());
        while (true) {
            try {
                Thread.sleep((forcing || rgdActive) ? 500L : 1000L);
                step();
            } catch (Throwable t) {
                note("step failed: ", t);
                try {
                    Thread.sleep(5000L);
                } catch (Throwable ignored) {
                }
            }
        }
    }

    private void step() throws Exception {
        long now = System.currentTimeMillis();
        boolean disabled = new File(OFF).exists();
        refreshRgdConfig(now, false);
        boolean on = !disabled && cfgGfxKeep && carplayOnCockpit();
        if (on) {
            offSince = 0;
            if (!forcing) {
                forcing = true;
                reforces = 0;
                previous = getView();
                log(now, sb("CarPlay map up: view was ").append(viewName(previous)).append(", cluster to MAP").toString());
                force();
                lastForce = now;
            } else if (now - lastForce >= REFORCE_EVERY_MS && reforces < REFORCE_MAX && !onMap()) {
                reforces++;
                log(now, sb("cluster left MAP (view ").append(viewName(getView())).append("): back to MAP, ")
                        .append(reforces).append(" of ").append(REFORCE_MAX).toString());
                force();
                lastForce = now;
            }
        } else if (forcing) {
            if (offSince == 0) {
                offSince = now;
            } else if (now - offSince >= RESTORE_AFTER_MS) {
                forcing = false;
                offSince = 0;
                restore(now);
            }
        }
        try {
            stepRgd(now, disabled);
        } catch (Throwable t) {
            note("rgd step failed: ", t);
        }
    }

    private void force() throws Exception {
        try {
            Object cs = call(nav(), "getClusterService");
            if (cs != null) {
                try {
                    cs.getClass().getMethod("mostAvailable", new Class[] {Boolean.TYPE})
                            .invoke(cs, new Object[] {new Boolean(true)});
                } catch (Throwable ignored) {
                }
                try {
                    Object cil = call(cs, "getClusterInputListener");
                    if (cil != null) {
                        cil.getClass().getMethod("setFavoredViewMode", new Class[] {Integer.TYPE, Boolean.TYPE})
                                .invoke(cil, new Object[] {new Integer(MAP), new Boolean(false)});
                    }
                } catch (Throwable ignored) {
                }
            }
        } catch (Throwable ignored) {
        }
        setView(MAP);
        streetView(false);
        switchViewMode(MAP);
        logStatus();
    }

    private void restore(long now) throws Exception {
        int want = previous >= 0 ? previous : 4;
        setView(want);
        int valid = want;
        try {
            Object cs = call(nav(), "getClusterService");
            Object cvm = call(cs, "getClusterViewMode");
            valid = ((Integer) call(cvm, "getNewValidViewMode")).intValue();
            try {
                Object cil = call(cs, "getClusterInputListener");
                if (cil != null) {
                    cil.getClass().getMethod("setFavoredViewMode", new Class[] {Integer.TYPE, Boolean.TYPE})
                            .invoke(cil, new Object[] {new Integer(valid), new Boolean(false)});
                }
            } catch (Throwable ignored) {
            }
        } catch (Throwable t) {
            note("no stock validation, using the remembered view: ", t);
        }
        if (valid != want) {
            setView(valid);
        }
        streetView(valid == 3);
        switchViewMode(valid);
        log(now, sb("CarPlay map gone: cluster back to ").append(viewName(valid)).append(" (was ")
                .append(viewName(want)).append(')').toString());
        logStatus();
    }

    /* ---- CarPlay iAP2 -> AU57x HUD & KOMO Route Guidance Bridge -------- */

    private void refreshRgdConfig(long now, boolean forceReload) {
        if (!forceReload && lastConfigReadMs > 0L && now - lastConfigReadMs < 10000L) {
            return;
        }
        lastConfigReadMs = now;
        boolean direct = false;
        boolean sideStreets = true;
        boolean rgd = false;
        boolean gfxKeep = false;
        for (int i = CONF_PATHS.length - 1; i >= 0; i--) {
            File cf = new File(CONF_PATHS[i]);
            if (!cf.exists()) continue;
            /* The whole file: the shipped config is about 40 KB of comments,
             * and installed settings sit near its end. */
            String txt = readFileText(cf, (int) Math.min(Math.max(cf.length(), 1L), CONF_MAX));
            if (txt == null || txt.length() == 0) continue;
            String p = parseConfProp(txt, "CLUSTERMAP_RGD_PATH");
            if ("direct".equalsIgnoreCase(p)) {
                direct = true;
            } else if ("stock".equalsIgnoreCase(p)) {
                direct = false;
            }
            String r = parseConfProp(txt, "GAL_NAV_RGD_STATE");
            if (r.length() > 0) {
                rgd = "1".equals(r);
            }
            String g = parseConfProp(txt, "CLUSTERMAP_CARPLAY_GFX_KEEP");
            if (g.length() > 0) {
                gfxKeep = "1".equals(g);
            }
            String ss = parseConfProp(txt, "CLUSTERMAP_RGD_SIDESTREETS");
            if ("0".equals(ss) || "false".equalsIgnoreCase(ss) || "no".equalsIgnoreCase(ss)) {
                sideStreets = false;
            } else if ("1".equals(ss) || "true".equalsIgnoreCase(ss) || "yes".equalsIgnoreCase(ss)) {
                sideStreets = true;
            }
        }
        cfgForceDirectPath = direct;
        cfgSideStreetsEnabled = sideStreets;
        if (rgd != cfgRgdEnabled || gfxKeep != cfgGfxKeep) {
            log(now, sb("settings: HUD route guidance ").append(rgd ? "on" : "off")
                    .append(" (GAL_NAV_RGD_STATE), CarPlay cockpit map view ").append(gfxKeep ? "on" : "off")
                    .append(" (CLUSTERMAP_CARPLAY_GFX_KEEP)").toString());
        }
        cfgRgdEnabled = rgd;
        cfgGfxKeep = gfxKeep;
    }

    private void stepRgd(long now, boolean disabled) throws Exception {
        File f = new File(RGD_STATE);
        refreshRgdConfig(now, false);
        /* The car could not be cleared when the route ended: try again. */
        if (!rgdActive && (stopPending || arrivalInTab || stockArrival >= 0 || directArrivalSet)
                && clearTries < RGD_CLEAR_TRIES) {
            clearTries++;
            clearRgd(now);
        }
        if (!cfgRgdEnabled) {
            if (rgdActive) {
                stopRgd(now, "turned off (GAL_NAV_RGD_STATE)");
            }
            return;
        }
        if (disabled || new File(RGD_OFF).exists() || !f.exists()) {
            if (rgdActive) {
                stopRgd(now, "state file absent or disabled");
            } else {
                observeNativeRgi(now);
                if (now - lastRgdDiagLog >= 30000L) {
                    lastRgdDiagLog = now;
                    log(now, sb("RGD diag: stateFile=").append(f.exists()).append(" carplay=").append(carplayOnCockpit())
                            .append(" view=").append(viewName(getView())).toString());
                }
            }
            return;
        }
        long age = now - f.lastModified();
        boolean cockpitUp = carplayOnCockpit();
        boolean supervisorUp = new File(SUPERVISOR).exists();
        int dsiCp = dsiCarplayState();

        /* Immediate unplug / session-exit checks (confirmed on RS7 sloginfo:
         * usblauncher terminates mm-ipod and hmi unregisters DSICarplay within ~0.6s of cable pull):
         *  1. DSICarplay OSGi service unregistered after being active in this route
         *  2. carplay_cluster.sh supervisor (monitoring dio_manager) exited after being active */
        if (rgdActive) {
            if (sawDsiCarplayDuringRgd && dsiCp == 0) {
                stopRgd(now, "DSICarplay service unregistered (USB unplugged)");
                return;
            }
            if (sawSupervisorDuringRgd && !supervisorUp) {
                stopRgd(now, "CarPlay dio_manager supervisor exited (USB unplugged)");
                return;
            }
        }

        String text = readFileText(f, 3072);
        if (text == null || text.length() == 0) {
            tornPoll(now);
            return;
        }
        /* Reject half-written, truncated, or torn reads: the file must end with
         * '\n' and its LAST line must be end=<seq>. A shorter file written over a
         * longer one can leave the old tail after a matching end= line (#215). */
        int seq = parseIntProp(text, "seq", -1);
        int endSeq = lastLineEnd(text);
        if (text.charAt(text.length() - 1) != '\n' || seq < 0 || endSeq != seq) {
            if (now - lastIncompleteStateLog >= 5000L) {
                lastIncompleteStateLog = now;
                log(now, sb("RGD state file incomplete or torn (seq=").append(seq).append(", end=").append(endSeq)
                        .append("), skipping poll").toString());
            }
            tornPoll(now);
            return;
        }
        rgdTornPolls = 0;

        /* 3. Kernel /proc/<pid> liveness check on the writer PID (mm-ipod for CarPlay, gal for AA):
         *    - Prevents BOTH lingering arrows when the writer process exits mid-route on USB unplug
         *      AND ghost re-activation from an orphaned active=1 state file before next plug-in.
         *    - While /proc/<pid> is alive, RGD_STALE_MS does not fire even on multi-hour highway
         *      stretches with zero updates (so neither CarPlay nor AA needs keepalive rewrites). */
        int writerPid = parseIntProp(text, "pid", 0);
        if (isWriterPidDead(writerPid)) {
            if (rgdActive) {
                stopRgd(now, sb("writer pid ").append(writerPid).append(" exited (USB unplugged)").toString());
            }
            return;
        }
        if (age > RGD_STALE_MS && !isWriterPidAlive(writerPid) && !cockpitUp && dsiCp != 1 && !supervisorUp) {
            if (rgdActive) {
                stopRgd(now, "state stale and session stopped");
            }
            return;
        }

        int active = parseIntProp(text, "active", 0);
        int routeState = parseIntProp(text, "route_state", 0);
        int prevRouteState = parseIntProp(text, "prev_route_state", 0);
        int sourceSupport = parseIntProp(text, "source_support", -1);

        if (active != 1) {
            if (rgdActive) {
                boolean sessionAlive = sourceSupport != 0
                        && !(prevRouteState == 0 && sourceSupport < 0)
                        && (!sawCarplayCockpitDuringRgd || cockpitUp)
                        && (!sawSupervisorDuringRgd || supervisorUp)
                        && (!sawDsiCarplayDuringRgd || dsiCp != 0);
                if (routeState == 0 && sessionAlive && (prevRouteState == 5 || lastActiveRouteState == 5)) {
                    if (!rgdRerouteHeld) {
                        rgdRerouteHeld = true;
                        log(now, sb("RGD reroute hold: keeping HUD active across route_state=0 (prev=")
                                .append(prevRouteState).append(')').toString());
                    }
                    return;
                }
                if (routeState == 0 && sessionAlive) {
                    if (rgdZeroSince == 0L) {
                        rgdZeroSince = now;
                        return;
                    }
                    if (now - rgdZeroSince < RGD_ZERO_GRACE_MS) {
                        return;
                    }
                }
                stopRgd(now, sb("route ended (route_state=").append(routeState).append(", prev=").append(prevRouteState)
                        .append(", support=").append(sourceSupport).append(')').toString());
            } else {
                observeNativeRgi(now);
                if (now - lastRgdDiagLog >= 30000L) {
                    lastRgdDiagLog = now;
                    log(now, sb("RGD diag: idle seq=").append(seq).append(" active=").append(active).append(" route_state=")
                            .append(routeState).append(" ageMs=").append(age).append(" view=")
                            .append(viewName(getView())).toString());
                }
            }
            return;
        }

        rgdZeroSince = 0L;
        if (rgdRerouteHeld) {
            rgdRerouteHeld = false;
            log(now, sb("RGD reroute resumed: route_state=").append(routeState).toString());
        }
        lastActiveRouteState = routeState;
        if (cockpitUp) {
            sawCarplayCockpitDuringRgd = true;
        }
        if (supervisorUp) {
            sawSupervisorDuringRgd = true;
        }
        if (dsiCp == 1) {
            sawDsiCarplayDuringRgd = true;
        }

        boolean starting = !rgdActive;
        refreshRgdConfig(now, starting);
        /* The car's ClusterService path only, unless CLUSTERMAP_RGD_PATH=direct:
         * writing the HUD frame directly is the bigger step for a car not yet
         * tested, so it never starts on its own. */
        boolean wantStockPath = !cfgForceDirectPath;

        int mType = parseIntProp(text, "maneuver_type", -1);
        int turnAngle = parseIntProp(text, "turn_angle", 1000);
        boolean anglePresent = parseIntProp(text, "angle_present", 0) == 1;
        int junctionType = parseIntProp(text, "junction_type", -1);
        int[] junctionAngles = parseIntListProp(text, "junction_angles");
        int drivingSide = parseIntProp(text, "driving_side", -1);
        int distM = parseIntProp(text, "dist_m", 0);
        boolean distPresent = parseIntProp(text, "dist_present", 0) == 1;
        int destDistM = parseIntProp(text, "dest_dist_m", 0);
        boolean destDistPresent = parseIntProp(text, "dest_dist_present", 0) == 1;
        long remSec = parseLongProp(text, "rem_sec", 0L);
        boolean remPresent = parseIntProp(text, "rem_present", 0) == 1;
        /* Minutes after midnight, -1 when the phone gave none. */
        int arriveMin = parseIntProp(text, "arrive_present", 0) == 1 ? parseIntProp(text, "arrive_min", -1) : -1;
        if (arriveMin < 0 || arriveMin >= 1440) arriveMin = -1;
        String currentRoad = parseStrProp(text, "current_road");
        String turnRoad = parseStrProp(text, "turn_road");
        String turnDesc = parseStrProp(text, "turn_desc");
        String exitInfo = parseStrProp(text, "exit_info");
        String destName = parseStrProp(text, "dest_name");
        String sourceName = parseStrProp(text, "source_name");

        int mainElement;
        int direction;
        boolean calcOrReroute = (routeState == 3 || routeState == 5) && mType < 0;
        if (calcOrReroute) {
            mainElement = (routeState == 3) ? ManeuverMapper.CALC_ROUTE : ManeuverMapper.RECALC_ROUTE;
            direction = ManeuverMapper.DIR_STRAIGHT;
        } else {
            int[] mapped = ManeuverMapper.map(mType, turnAngle, junctionType, drivingSide, anglePresent);
            mainElement = mapped[0];
            direction = mapped[1];
        }
        short[] rgiStream = calcOrReroute
                ? ManeuverMapper.buildDdp2RgiStream(mainElement, direction, -1)
                : ManeuverMapper.buildDdp2RgiStream(mainElement, direction, mType,
                        junctionType, drivingSide, junctionAngles, turnAngle, anglePresent, cfgSideStreetsEnabled);
        String rgiStr = formatShortArray(rgiStream);

        int bar = ManeuverMapper.computeBargraph(mType, distM, distPresent);
        String turnStreet = turnRoad.length() > 0 ? turnRoad : (turnDesc.length() > 0 ? turnDesc : destName);
        if (turnStreet.length() == 0 && sourceName.length() > 0) {
            turnStreet = sourceName;
        }
        String currentStreet = currentRoad.length() > 0 ? currentRoad : turnStreet;

        /* Even when state hasn't changed, check stock path Frame 5 verification and rgActive re-assert */
        Object cs = call(nav(), "getClusterService");
        if (cs == null) {
            return;
        }
        boolean reassertNeeded = false;
        if (!starting && wantStockPath) {
            reassertNeeded = !readClusterRgActive(cs);
            int req5 = readFrame5StatusRequest(cs);
            if (req5 > 0 && !stockFrame5Verified) {
                stockFrame5Verified = true;
                log(now, sb("RGD stock path verified: Frame 5 active (req5=").append(req5)
                        .append(", activeFrame=").append(readActiveNaviFrame(cs)).append(')').toString());
            } else if (!stockFrame5Verified && !stockFrame5MissLogged && req5 != -99 && req5 <= 0
                    && now - rgdSessionStartMs >= RGD_STOCK_VERIFY_MS) {
                stockFrame5MissLogged = true;
                log(now, sb("RGD stock path: Frame 5 not active after ").append(now - rgdSessionStartMs)
                        .append("ms (req5=").append(req5).append(", activeFrame=").append(readActiveNaviFrame(cs))
                        .append("); CLUSTERMAP_RGD_PATH=direct writes it directly").toString());
            }
        }

        boolean pathSwitched = !starting && (wantStockPath != rgdUsingStockPath);
        boolean again = starting || pathSwitched || reassertNeeded;
        int dist = distPresent ? distM : -1;
        int destDist = destDistPresent ? destDistM : -1;
        /* The cockpit shows the arrival time or the minutes left, not both. */
        long remMin = arriveMin < 0 && remPresent ? remSec / 60L : -1L;

        /* The car redraws whatever it is given, changed or not, and phones send a new
         * time left every second: only what changed goes out, or the arrow blinks. */
        boolean refresh = now - lastRgdPush >= RGD_REFRESH_MS;
        boolean arrow = again || refresh
                || mainElement != lastMainElem
                || direction != lastDir
                || !rgiStr.equals(lastRgiStr);
        boolean turn = arrow
                || dist != lastDistM
                || bar != lastBar
                || !turnStreet.equals(lastTurnStreet)
                || !currentStreet.equals(lastCurrentStreet)
                || !exitInfo.equals(lastExitInfo);
        boolean arrivalChanged = again || arriveMin != lastArriveMin;
        /* One the car refused is given again with the next refresh. */
        boolean arrivalDue = arrivalChanged
                || (refresh && (arrivalRefused || stockArrival != arriveMin || (arriveMin < 0 && directArrivalSet)));
        boolean destChanged = destDist != lastDestDistM;
        boolean trip = refresh || arrivalChanged || destChanged || remMin != lastRemMin;
        /* The tab once more after a change, as the car may draw its own over it, then now and
         * then. What failed waits for the refresh. */
        boolean tab = arriveMin < 0 ? arrivalInTab && (arrivalChanged || refresh)
                : arrivalChanged || (refresh && (!arrivalInTab || arrivalTabAgain))
                        || now - lastArrivalTab >= RGD_TAB_REFRESH_MS;
        if (!turn && !trip && !tab) {
            return;
        }

        boolean iconOrTextChanged = starting
                || pathSwitched
                || mainElement != lastMainElem
                || direction != lastDir
                || !rgiStr.equals(lastRgiStr)
                || !turnStreet.equals(lastTurnStreet)
                || bar != lastBar
                || dist != lastDistM;

        if (starting) {
            rgdSessionStartMs = now;
            stockFrame5Verified = false;
            stockFrame5MissLogged = false;
            ownRouteLogged = false;
            stopPending = false;
            log(now, sb("RGD session starting: path=").append(wantStockPath ? "stock" : "direct")
                    .append(" sideStreets=").append(cfgSideStreetsEnabled)
                    .append(cfgForceDirectPath ? " (forced by CLUSTERMAP_RGD_PATH=direct)" : "").toString());
        }

        rgdActive = true;
        rgdUsingStockPath = wantStockPath;
        lastMainElem = mainElement;
        lastDir = direction;
        lastRgiStr = rgiStr;
        lastDistM = dist;
        lastBar = bar;
        lastDestDistM = destDist;
        lastRemMin = remMin;
        lastArriveMin = arriveMin;
        lastTurnStreet = turnStreet;
        lastCurrentStreet = currentStreet;
        lastExitInfo = exitInfo;
        if (arrow) lastRgdPush = now;

        if (iconOrTextChanged) {
            log(now, new StringBuffer(240)
                    .append("RGD update [").append(wantStockPath ? "stock" : "direct").append("]: src=").append(sourceName)
                    .append(" state=").append(routeState)
                    .append(" mt=").append(mType)
                    .append(" angle=").append(turnAngle)
                    .append(" -> rgi=").append(rgiStr)
                    .append(" dist=").append(distPresent ? distM : -1)
                    .append("m bar=").append(bar)
                    .append(" road_len=").append(turnStreet.length()).toString());
        }

        if (wantStockPath) {
            pushRgdStockPath(now, cs, starting || pathSwitched, reassertNeeded,
                    arrow, turn, trip, arrivalDue,
                    mainElement, direction, rgiStream,
                    distM, distPresent, bar, destDistM, destDistPresent,
                    remSec, remPresent, arriveMin, currentStreet, turnStreet, exitInfo);
            int req5Now = readFrame5StatusRequest(cs);
            if (starting || pathSwitched) {
                log(now, sb("RGD stock start status: req5=").append(req5Now).append(" activeFrame=")
                        .append(readActiveNaviFrame(cs)).toString());
            }
            if (req5Now > 0 && !stockFrame5Verified) {
                stockFrame5Verified = true;
                log(now, sb("RGD stock path verified: Frame 5 active (req5=").append(req5Now)
                        .append(", activeFrame=").append(readActiveNaviFrame(cs)).append(')').toString());
            }
        } else if (turn || trip) {
            if (stockArrival >= 0) {
                try {
                    updateArrivalTime(cs, -1);
                    stockArrival = -1;
                } catch (Throwable ignored) {
                }
            }
            /* On the direct path the HUD text carries the distance to the destination too. */
            pushRgdDirectPath(cs, starting || pathSwitched, iconOrTextChanged, destChanged, mType, mainElement, direction,
                    rgiStream, distM, distPresent, bar, destDistM, destDistPresent,
                    remSec, remPresent, arriveMin, currentStreet, turnStreet, exitInfo);
        }
        if (tab) {
            lastArrivalTab = now;
            arrivalTabAgain = arrivalChanged;
            showArrivalTab(now, cs, arriveMin);
        }
    }

    /* One torn read is a write in progress; minutes of them, a writer that died in one. */
    private void tornPoll(long now) {
        if (rgdActive && ++rgdTornPolls >= RGD_TORN_POLLS) {
            stopRgd(now, "state file incomplete for 3 min");
        }
    }

    private void pushRgdStockPath(long now, Object cs, boolean starting, boolean reassertNeeded,
                                  boolean arrow, boolean turn, boolean trip, boolean arrivalDue,
                                  int mainElement, int direction, short[] rgiStream,
                                  int distM, boolean distPresent, int bar,
                                  int destDistM, boolean destDistPresent,
                                  long remSec, boolean remPresent, int arriveMin,
                                  String currentStreet, String turnStreet, String exitInfo) throws Exception {
        Class strClass = "".getClass();
        boolean cockpitMap = carplayOnCockpit();
        if (cockpitMap) {
            try {
                cs.getClass().getMethod("mostAvailable", new Class[] {Boolean.TYPE})
                        .invoke(cs, new Object[] {new Boolean(true)});
            } catch (Throwable ignored) {
            }
        }

        /* 1. Activate stock ClusterService route guidance (or re-assert if native nav cleared it). */
        if (starting || reassertNeeded) {
            if (reassertNeeded && !starting) {
                log(now, "RGD stock re-assert: ClusterService.rgActive was false; calling updateRgActive(true)");
            }
            cs.getClass().getMethod("updateRgActive", new Class[] {Boolean.TYPE})
                    .invoke(cs, new Object[] {new Boolean(true)});
            if (cockpitMap && getView() != MAP) {
                try {
                    setView(MAP);
                    streetView(false);
                    switchViewMode(MAP);
                } catch (Throwable ignored) {
                }
            }
        }

        if (turn) {
            pushStockTurn(cs, starting, arrow, rgiStream, distM, distPresent, bar, currentStreet, turnStreet, exitInfo);
        }
        if (trip) {
            pushStockTrip(cs, starting, arrivalDue, destDistM, destDistPresent, remSec, remPresent, arriveMin);
        }

        /* 5. KOMO RouteInfoElement (DSIKOMOView); without a turn distance it shows the destination's. */
        if (turn || !distPresent) {
            String dText = formatClusterDistance(cs, "distanceToManeuver", distM, distPresent);
            String destCell0 = formatClusterDistance(cs, "distanceToDestination", destDistM, destDistPresent);
            pushKomoRouteInfo(cs, starting, mainElement, direction, dText, destCell0, remSec, remPresent, turnStreet, exitInfo);
        }
    }

    private static void pushStockTurn(Object cs, boolean starting, boolean arrow, short[] rgiStream,
                                      int distM, boolean distPresent, int bar,
                                      String currentStreet, String turnStreet, String exitInfo) throws Exception {
        Class strClass = "".getClass();
        /* 2. Street labels (must precede refreshDistanceToNextManeuver because stock
         *    setKombiStreetInformation clears lastTurnToStreet on showBargraph true -> false). */
        String turnStreetForHud = turnStreet;
        if (exitInfo.length() > 0 && turnStreet.length() > 0 && turnStreet.indexOf(exitInfo) < 0) {
            turnStreetForHud = sb("[").append(exitInfo).append("] ").append(turnStreet).toString();
        } else if (turnStreetForHud.length() == 0 && currentStreet.length() > 0) {
            turnStreetForHud = currentStreet;
        }
        cs.getClass().getMethod("updateCurrentStreet", new Class[] {strClass})
                .invoke(cs, new Object[] {currentStreet});
        cs.getClass().getMethod("updateTurnToStreet", new Class[] {strClass, Boolean.TYPE})
                .invoke(cs, new Object[] {turnStreetForHud, new Boolean(true)});

        /* 3. Graphical arrow + intersection/roundabout side-street rays (HMI model 52 -> CombiRGIWidget). */
        if (arrow) {
            cs.getClass().getMethod("updateRGIString", new Class[] {rgiStream.getClass()})
                    .invoke(cs, new Object[] {rgiStream});
        }

        /* 4. Distance to next maneuver + bargraph via stock DSIResponseContainer + ClusterService
         *    (formats units/quarter-miles, updates models 48 & 49, street choice 53, and DSIKOMONavInfo;
         *    CommandTypeScreenUpdateNavi automatically prepends CombiSign 13 without ASCII "R >>"). */
        try {
            boolean showDist = distPresent && distM > 0;
            boolean showBar = bar >= 0;
            Class dtnmClass = Class.forName("org.dsi.ifc.navigation.DistanceToNextManeuver");
            Object dtnm = dtnmClass.getConstructor(
                    new Class[] {Boolean.TYPE, Integer.TYPE, Boolean.TYPE, Integer.TYPE})
                    .newInstance(new Object[] {
                        new Boolean(showDist),
                        new Integer(distPresent && distM >= 0 ? distM : 0),
                        new Boolean(showBar),
                        new Integer(showBar ? bar : 0)
                    });
            Object dsiResp = Class.forName("de.audi.tghu.navi.app.command.DSIResponseContainer")
                    .getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
            dsiResp.getClass().getMethod("setDistanceToNextManeuver", new Class[] {dtnmClass})
                    .invoke(dsiResp, new Object[] {dtnm});
            cs.getClass().getMethod("refreshDistanceToNextManeuver", new Class[0])
                    .invoke(cs, new Object[0]);
        } catch (Throwable t) {
            if (starting) note("rgd stock refreshDistanceToNextManeuver failed: ", t);
        }
    }

    private void pushStockTrip(Object cs, boolean starting, boolean arrivalDue,
                               int destDistM, boolean destDistPresent,
                               long remSec, boolean remPresent, int arriveMin) {
        /* Destination distance & remaining travel time via ClusterService's own private helpers
         *    (leaves shared TripHandler untouched so main MMI navigation is unaffected). */
        try {
            Method mUpdDest = cs.getClass().getDeclaredMethod("updateDistanceToDestination",
                    new Class[] {Integer.TYPE});
            mUpdDest.setAccessible(true);
            mUpdDest.invoke(cs, new Object[] {new Integer(destDistPresent && destDistM > 0 ? destDistM : 0)});

            /* One of the two, as stock refreshTravelParameters does: the arrival when the
             * phone gives it (the cockpit's NAV tab shows it), else the time left. */
            if (arrivalDue && (arriveMin >= 0 || stockArrival >= 0 || directArrivalSet)) {
                arrivalRefused = true;
                try {
                    updateArrivalTime(cs, arriveMin);
                    stockArrival = arriveMin;
                    directArrivalSet = false;
                    arrivalRefused = false;
                } catch (Throwable t) {
                    if (starting) note("rgd stock updateArrivalTime failed: ", t);
                }
            }
            if (arriveMin < 0) {
                Method mUpdRtt = cs.getClass().getDeclaredMethod("updateRemainingTravelTime",
                        new Class[] {Boolean.TYPE, Long.TYPE});
                mUpdRtt.setAccessible(true);
                mUpdRtt.invoke(cs, new Object[] {
                    new Boolean(remPresent && remSec >= 0L),
                    new Long(remPresent && remSec >= 0L ? remSec * 1000L : 0L)
                });
            }

            Field fTpg = cs.getClass().getDeclaredField("travelParametersGroup");
            fTpg.setAccessible(true);
            Object tpg = fTpg.get(cs);
            if (tpg != null) {
                tpg.getClass().getMethod("flush", new Class[0]).invoke(tpg, new Object[0]);
            }
        } catch (Throwable t) {
            if (starting) note("rgd stock travelParameters update failed: ", t);
        }
    }

    /* The stock call takes a time in ms and only splits it into days, hours and
     * minutes (DateMetric), so minutes after midnight need no clock. -1 takes it back. */
    private static void updateArrivalTime(Object cs, int arriveMin) throws Exception {
        Method m = cs.getClass().getDeclaredMethod("updateArrivalTime", new Class[] {Boolean.TYPE, Long.TYPE});
        m.setAccessible(true);
        m.invoke(cs, new Object[] {
            new Boolean(arriveMin >= 0), new Long(arriveMin >= 0 ? arriveMin * 60000L : 0L)
        });
    }

    /* The cockpit's NAV tab shows a flag and the arrival time, but the stock screen
     * (kombiNavMost) does so only while the car's own navigation guides (model 40779 = 2).
     * Menus and voice control read that model too, so it stays as it is and the text goes
     * out the way CommandTypeScreenUpdateNavi.updateTimeOfArrival sends it: frame 4, cell 2.
     * The car's element bank keeps the tab's own text, which goes back when the time is gone. */
    private void showArrivalTab(long now, Object cs, int arriveMin) {
        if (arriveMin < 0 && !arrivalInTab) return;
        try {
            String flag = combiSign(120);
            String own = ownTabText();
            if (own != null && flag.length() > 0 && own.startsWith(flag)) {
                arrivalInTab = false; /* the car's own route has its arrival time there */
                if (arriveMin >= 0 && !ownRouteLogged) {
                    ownRouteLogged = true;
                    log(now, "RGD: the car's own navigation is guiding too; its arrival time stays in the NAV tab");
                }
                return;
            }
            String text;
            if (arriveMin >= 0) {
                text = sb(flag).append(arrivalText(cs, arriveMin)).toString();
            } else {
                text = own != null && own.length() > 0 ? own : sb(combiSign(121)).append("NAV").toString();
            }

            Field fCombi = cs.getClass().getDeclaredField("combiService");
            fCombi.setAccessible(true);
            Object combi = fCombi.get(cs);
            if (combi == null) return;
            Field fCq = combi.getClass().getDeclaredField("commandQueue");
            fCq.setAccessible(true);
            Object dsiCtrl = call(fCq.get(combi), "getDSIController");
            Field fFsh = combi.getClass().getDeclaredField("frameStatusHandler");
            fFsh.setAccessible(true);
            Object fsh = fFsh.get(combi);
            if (dsiCtrl == null || fsh == null) return;
            dsiCtrl.getClass().getMethod("updateText",
                    new Class[] {Integer.TYPE, Short.TYPE, "".getClass(), Short.TYPE, Boolean.TYPE})
                    .invoke(dsiCtrl, new Object[] {
                        new Integer(4), new Short((short) 2), text, new Short((short) 0), new Boolean(false)
                    });
            boolean wasInTab = arrivalInTab;
            if (arriveMin >= 0) arrivalInTab = true; /* to be taken back, even if the redraw fails */
            fsh.getClass().getMethod("updateFrame", new Class[] {Integer.TYPE, Integer.TYPE, Integer.TYPE})
                    .invoke(fsh, new Object[] {new Integer(0), new Integer(4), new Integer(2)});
            arrivalInTab = arriveMin >= 0;
            if (arrivalInTab != wasInTab) {
                log(now, sb("RGD arrival time ").append(arrivalInTab ? "put in" : "taken out of")
                        .append(" the NAV tab").toString());
            }
        } catch (Throwable t) {
            if (!arrivalTabFailed) {
                arrivalTabFailed = true;
                note("rgd arrival time in the NAV tab failed: ", t);
            }
        }
    }

    /* What the car's own screen has for the tab: "NAV", or its own route's arrival time. */
    private static String ownTabText() throws Exception {
        Object bank = Class.forName("de.audi.atip.hmi.combi.ddp2.CombiElementBankDDP2")
                .getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
        Object element = bank.getClass().getMethod("getFlag", new Class[] {Integer.TYPE})
                .invoke(bank, new Object[] {new Integer(11)});
        return (String) element.getClass().getMethod("getText", new Class[0]).invoke(element, new Object[0]);
    }

    private static boolean ownRouteGuides() {
        try {
            String flag = combiSign(120);
            String own = ownTabText();
            return own != null && flag.length() > 0 && own.startsWith(flag);
        } catch (Throwable t) {
            return false;
        }
    }

    /* As DateMetric writes it: 15:44, or on a 12-hour clock 3:44 and the car's a.m./p.m. sign. */
    private static String arrivalText(Object cs, int arriveMin) throws Exception {
        Field f = cs.getClass().getDeclaredField("etaDateMetric");
        f.setAccessible(true);
        Object metric = f.get(cs);
        boolean twelve = ((Integer) metric.getClass().getMethod("getTimeFormat", new Class[0])
                .invoke(metric, new Object[0])).intValue() == 11;
        int hour = arriveMin / 60;
        int minute = arriveMin % 60;
        StringBuffer text = new StringBuffer(16);
        text.append(!twelve ? hour : hour % 12 == 0 ? 12 : hour % 12).append(':');
        if (minute < 10) text.append('0');
        text.append(minute);
        if (twelve) text.append(combiSign(hour < 12 ? 14 : 15));
        return text.toString();
    }

    private static String combiSign(int id) throws Exception {
        Object sign = Class.forName("de.audi.atip.hmi.combi.ddp2.CombiSignConverter")
                .getMethod("convertSign", new Class[] {Integer.TYPE})
                .invoke(null, new Object[] {new Integer(id)});
        return sign != null ? sign.toString() : "";
    }

    private void pushRgdDirectPath(Object cs, boolean starting, boolean flushHud, boolean flushText,
                                   int maneuverType, int mainElement, int direction, short[] rgiStream,
                                   int distM, boolean distPresent, int bar,
                                   int destDistM, boolean destDistPresent,
                                   long remSec, boolean remPresent, int arriveMin,
                                   String currentStreet, String turnStreet, String exitInfo) throws Exception {
        Class strClass = "".getClass();

        /* 1. Mark ClusterService.rgActive = true directly for the direct DDP2 path */
        try {
            Field fRg = cs.getClass().getDeclaredField("rgActive");
            fRg.setAccessible(true);
            fRg.setBoolean(cs, true);
        } catch (Throwable ignored) {
        }
        try {
            Field fRgiValid = cs.getClass().getDeclaredField("rgiDataValid");
            fRgiValid.setAccessible(true);
            fRgiValid.setBoolean(cs, true);
        } catch (Throwable ignored) {
        }

        /* 2. Update distance/time metrics and KOMO (DSIKOMONavInfo) directly */
        try {
            updateMetricMeters(cs, "distanceToManeuver", distPresent && distM >= 0 ? distM : 0);
            updateMetricMeters(cs, "distanceToDestination", destDistPresent && destDistM >= 0 ? destDistM : 0);
        } catch (Throwable ignored) {
        }
        try {
            Field fKm = cs.getClass().getDeclaredField("komoManager");
            fKm.setAccessible(true);
            Object km = fKm.get(cs);
            if (km != null) {
                Object navInfo = call(km, "getDSIKOMONavInfo");
                if (navInfo != null) {
                    boolean showDist = distPresent && distM >= 0;
                    navInfo.getClass().getMethod("setDistanceToNextManeuver",
                            new Class[] {Long.TYPE, Integer.TYPE, Boolean.TYPE})
                            .invoke(navInfo, new Object[] {
                                new Long(showDist ? (long) (distM * 10) : 0L),
                                new Integer(1),
                                new Boolean(showDist)
                            });
                    try {
                        navInfo.getClass().getMethod("setCurrentStreet", new Class[] {strClass})
                                .invoke(navInfo, new Object[] {currentStreet});
                    } catch (Throwable ignored) {
                    }
                    navInfo.getClass().getMethod("setTurnToStreet", new Class[] {strClass, strClass})
                            .invoke(navInfo, new Object[] {turnStreet, exitInfo});
                    navInfo.getClass().getMethod("setDistanceToDestination",
                            new Class[] {Long.TYPE, Integer.TYPE, Boolean.TYPE})
                            .invoke(navInfo, new Object[] {
                                new Long(destDistPresent && destDistM >= 0 ? (long) (destDistM * 10) : 0L),
                                new Integer(1),
                                new Boolean(destDistPresent && destDistM >= 0)
                            });
                    navInfo.getClass().getMethod("setETA",
                            new Class[] {Integer.TYPE, Short.TYPE, Short.TYPE, Short.TYPE, Boolean.TYPE, Boolean.TYPE})
                            .invoke(navInfo, new Object[] {
                                new Integer(0),
                                new Short((short) 0),
                                new Short((short) (arriveMin >= 0 ? arriveMin / 60 : 0)),
                                new Short((short) (arriveMin >= 0 ? arriveMin % 60 : 0)),
                                new Boolean(arriveMin >= 0),
                                new Boolean(false)
                            });
                    directArrivalSet = arriveMin >= 0;
                }
            }
        } catch (Throwable t) {
            if (starting) note("rgd DSIKOMONavInfo update failed: ", t);
        }

        String dText = formatClusterDistance(cs, "distanceToManeuver", distM, distPresent);
        String destCell0 = formatClusterDistance(cs, "distanceToDestination", destDistM, destDistPresent);

        /* 3. KOMO RouteInfoElement (DSIKOMOView) */
        pushKomoRouteInfo(cs, starting, mainElement, direction, dText, destCell0, remSec, remPresent, turnStreet, exitInfo);

        /* 4. Direct DDP2 Frame 5 (RGI_EXT) HUD update, with what failed the last time */
        boolean flushArrow = flushHud || starting || hudPending == 2;
        if (flushArrow || flushText || hudPending == 1) {
            String prefix = ManeuverMapper.formatHudTurnPrefix(mainElement, direction, maneuverType, exitInfo);
            String topCell1;
            if (dText.length() > 0) {
                topCell1 = sb(prefix).append(' ').append(dText).toString();
            } else if (destCell0.length() > 0) {
                topCell1 = sb(prefix).append(' ').append(destCell0).toString();
            } else {
                topCell1 = prefix;
            }
            String bottomCell2 = turnStreet;
            if (exitInfo.length() > 0 && turnStreet.length() > 0 && turnStreet.indexOf(exitInfo) < 0) {
                bottomCell2 = sb("[").append(exitInfo).append("] ").append(turnStreet).toString();
            } else if (bottomCell2.length() == 0 && currentStreet.length() > 0) {
                bottomCell2 = currentStreet;
            }
            boolean written = pushHudFrame5(cs, starting, topCell1, true, destCell0, bottomCell2, bar,
                    flushArrow ? rgiStream : null);
            hudPending = written ? 0 : flushArrow ? 2 : 1;
        }
    }

    private static void pushKomoRouteInfo(Object cs, boolean starting, int mainElement, int direction,
                                          String dText, String destCell0, long remSec, boolean remPresent,
                                          String turnStreet, String exitInfo) {
        try {
            Class meClass = Class.forName("org.dsi.ifc.komoview.ManeuverElement");
            Object me = meClass.newInstance();
            meClass.getField("element").setInt(me, mainElement);
            meClass.getField("direction").setShort(me, (short) direction);
            meClass.getField("attribute").setInt(me, 0);
            Object meArr = Array.newInstance(meClass, 1);
            Array.set(meArr, 0, me);

            Class rieClass = Class.forName("org.dsi.ifc.komoview.RouteInfoElement");
            Object rie = rieClass.newInstance();
            String remStr = remPresent ? String.valueOf(remSec / 60L) : "";
            rieClass.getField("distanceToElement").set(rie, dText.length() > 0 ? dText : destCell0);
            /* rem_sec is to the destination: no phone gives the time to the turn here. */
            rieClass.getField("estimatedTimeToElement").set(rie, dText.length() > 0 ? "" : remStr);
            rieClass.getField("distanceToManeuver").set(rie, dText);
            rieClass.getField("estimatedTimeToManeuver").set(rie, "");
            rieClass.getField("routeInfoElementType").setInt(rie, 3);
            rieClass.getField("maneuverDescriptor").set(rie, meArr);
            rieClass.getField("turnToStreet").set(rie, turnStreet);
            rieClass.getField("exitNumber").set(rie, exitInfo);

            Object rieArr = Array.newInstance(rieClass, 2);
            Array.set(rieArr, 0, rie);
            Array.set(rieArr, 1, rie);
            cs.getClass().getMethod("setRouteInfo", new Class[] {rieArr.getClass()})
                    .invoke(cs, new Object[] {rieArr});
        } catch (Throwable t) {
            if (starting) note("rgd setRouteInfo failed: ", t);
        }
    }

    private static boolean readClusterRgActive(Object cs) {
        try {
            Field fRg = cs.getClass().getDeclaredField("rgActive");
            fRg.setAccessible(true);
            return fRg.getBoolean(cs);
        } catch (Throwable t) {
            return true;
        }
    }

    private static int readFrame5StatusRequest(Object cs) {
        try {
            Field fCombi = cs.getClass().getDeclaredField("combiService");
            fCombi.setAccessible(true);
            Object combi = fCombi.get(cs);
            if (combi == null) return -99;
            Field fFsh = combi.getClass().getDeclaredField("frameStatusHandler");
            fFsh.setAccessible(true);
            Object fsh = fFsh.get(combi);
            if (fsh == null) return -99;
            return ((Integer) fsh.getClass().getMethod("getFrameStatusRequest", new Class[] {Integer.TYPE})
                    .invoke(fsh, new Object[] {new Integer(5)})).intValue();
        } catch (Throwable t) {
            return -99;
        }
    }

    private static int readActiveNaviFrame(Object cs) {
        try {
            Field fCombi = cs.getClass().getDeclaredField("combiService");
            fCombi.setAccessible(true);
            Object combi = fCombi.get(cs);
            if (combi == null) return -99;
            Field fFsh = combi.getClass().getDeclaredField("frameStatusHandler");
            fFsh.setAccessible(true);
            Object fsh = fFsh.get(combi);
            if (fsh == null) return -99;
            return ((Integer) fsh.getClass().getMethod("getActiveNaviFrameID", new Class[0])
                    .invoke(fsh, new Object[0])).intValue();
        } catch (Throwable t) {
            return -99;
        }
    }

    static boolean pushHudFrame5(Object cs, boolean starting, String cell1TopText, boolean prependSign13,
                              String cell0DestText, String cell2BottomText, int bar) {
        short[] defaultRgi = ManeuverMapper.buildDdp2RgiStream(
                ManeuverMapper.FOLLOW_STREET, ManeuverMapper.DIR_STRAIGHT, ManeuverMapper.MT_STRAIGHT_AHEAD);
        return pushHudFrame5(cs, starting, cell1TopText, prependSign13, cell0DestText, cell2BottomText, bar, defaultRgi);
    }

    /* Without an rgiStream only the texts go out: the arrow and the bar stay as they are. */
    static boolean pushHudFrame5(Object cs, boolean starting, String cell1TopText, boolean prependSign13,
                              String cell0DestText, String cell2BottomText, int bar, short[] rgiStream) {
        if (cs == null) return false;
        try {
            Class strClass = "".getClass();
            String topWithSign = cell1TopText != null ? cell1TopText : "";
            if (prependSign13 && topWithSign.length() > 0) {
                try {
                    Object sign13 = Class.forName("de.audi.atip.hmi.combi.ddp2.CombiSignConverter")
                            .getMethod("convertSign", new Class[] {Integer.TYPE})
                            .invoke(null, new Object[] {new Integer(13)});
                    if (sign13 != null) {
                        topWithSign = sb(sign13.toString()).append(topWithSign).toString();
                    }
                } catch (Throwable ignored) {
                }
            }
            String destStr = cell0DestText != null ? cell0DestText : "";
            String bottomStr = cell2BottomText != null ? cell2BottomText : "";

            /* Keep CombiElementBankDDP2 in sync for both Frame 5 (RGI_EXT) and Frame 6 (MOST)
             * so background repaints of kombiNavMost (Frame 6) never overwrite Frame 5 Cell 2
             * with an empty street name via CommandTypeScreenUpdateNavi.updateBCRoll(). */
            try {
                Object bank = Class.forName("de.audi.atip.hmi.combi.ddp2.CombiElementBankDDP2")
                        .getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
                Method getInt = bank.getClass().getMethod("getIntegerElementAt", new Class[] {Integer.TYPE, Integer.TYPE});
                Method getTxt = bank.getClass().getMethod("getTextElementAt", new Class[] {Integer.TYPE, Integer.TYPE});

                for (int fId = 5; fId <= 6; fId++) {
                    Integer frameObj = new Integer(fId);
                    Object distBar = getInt.invoke(bank, new Object[] {new Integer(20), frameObj});
                    if (distBar != null) {
                        distBar.getClass().getMethod("setValue", new Class[] {Integer.TYPE})
                                .invoke(distBar, new Object[] {new Integer(bar >= 0 ? bar : -1)});
                        distBar.getClass().getField("dirty").setBoolean(distBar, false);
                    }
                    Object navDistMan = getTxt.invoke(bank, new Object[] {new Integer(3), frameObj});
                    if (navDistMan != null) {
                        navDistMan.getClass().getMethod("setText", new Class[] {strClass})
                                .invoke(navDistMan, new Object[] {cell1TopText != null ? cell1TopText : ""});
                        navDistMan.getClass().getField("deleteText").setBoolean(navDistMan, false);
                        navDistMan.getClass().getField("dirty").setBoolean(navDistMan, false);
                    }
                    Object navDistDest = getTxt.invoke(bank, new Object[] {new Integer(4), frameObj});
                    if (navDistDest != null) {
                        navDistDest.getClass().getMethod("setText", new Class[] {strClass})
                                .invoke(navDistDest, new Object[] {destStr});
                        navDistDest.getClass().getField("deleteText").setBoolean(navDistDest, false);
                        navDistDest.getClass().getField("dirty").setBoolean(navDistDest, false);
                    }
                    Object navStreet = getTxt.invoke(bank, new Object[] {new Integer(5), frameObj});
                    if (navStreet != null) {
                        navStreet.getClass().getMethod("setText", new Class[] {strClass})
                                .invoke(navStreet, new Object[] {bottomStr});
                        navStreet.getClass().getField("deleteText").setBoolean(navStreet, false);
                        navStreet.getClass().getField("dirty").setBoolean(navStreet, false);
                    }
                }
                if (rgiStream != null) {
                    Object rgiElem = bank.getClass().getMethod("getRGIElement", new Class[0])
                            .invoke(bank, new Object[0]);
                    if (rgiElem != null) {
                        rgiElem.getClass().getField("rgiStream").set(rgiElem, rgiStream);
                        rgiElem.getClass().getField("dirty").setBoolean(rgiElem, false);
                    }
                }
            } catch (Throwable ignored) {
            }

            /* Drive DSIDDP20Controller and CombiFrameStatusHandler directly on Frame 5 (RGI_EXT) */
            Field fCombi = cs.getClass().getDeclaredField("combiService");
            fCombi.setAccessible(true);
            Object combi = fCombi.get(cs);
            if (combi == null) return false;

            Field fCq = combi.getClass().getDeclaredField("commandQueue");
            fCq.setAccessible(true);
            Object cq = fCq.get(combi);
            Field fFsh = combi.getClass().getDeclaredField("frameStatusHandler");
            fFsh.setAccessible(true);
            Object fsh = fFsh.get(combi);
            if (cq == null || fsh == null) return false;

            Object dsiCtrl = call(cq, "getDSIController");
            if (dsiCtrl == null) return false;

            try {
                Class.forName("de.audi.tghu.combi.ddp2.CombiApplicationStatusHandler")
                        .getMethod("setRGState", new Class[] {Integer.TYPE})
                        .invoke(null, new Object[] {new Integer(6)});
            } catch (Throwable ignored) {
            }
            if (starting) {
                try {
                    Class.forName("de.audi.tghu.combi.ddp2.fw.CombiModelAccess")
                            .getMethod("setCombiRouteGuidanceStateChoiceValue", new Class[] {Integer.TYPE})
                            .invoke(null, new Object[] {new Integer(2)});
                } catch (Throwable ignored) {
                }
                try {
                    dsiCtrl.getClass().getMethod("applicationNaviUpdate", new Class[] {Integer.TYPE, Integer.TYPE})
                            .invoke(dsiCtrl, new Object[] {new Integer(3), new Integer(6)});
                } catch (Throwable ignored) {
                }
                try {
                    fsh.getClass().getMethod("updateFrame", new Class[] {Integer.TYPE, Integer.TYPE, Integer.TYPE})
                            .invoke(fsh, new Object[] {new Integer(0), new Integer(4), new Integer(2)});
                } catch (Throwable ignored) {
                }
            }

            if (rgiStream != null) {
                try {
                    Method mMan = dsiCtrl.getClass().getMethod("setManeuver",
                            new Class[] {Integer.TYPE, rgiStream.getClass(), Boolean.TYPE});
                    mMan.invoke(dsiCtrl, new Object[] {
                        new Integer(5), rgiStream, new Boolean(true)
                    });
                } catch (Throwable ignored) {
                }
            }

            Method mUpdTxt = dsiCtrl.getClass().getMethod("updateText",
                    new Class[] {Integer.TYPE, Short.TYPE, strClass, Short.TYPE, Boolean.TYPE});
            mUpdTxt.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 0), destStr, new Short((short) 0), new Boolean(true)
            });
            mUpdTxt.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 1), topWithSign, new Short((short) 0), new Boolean(true)
            });
            mUpdTxt.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 2), bottomStr, new Short((short) 0), new Boolean(true)
            });

            Method mBar = dsiCtrl.getClass().getMethod("setDistanceBar",
                    new Class[] {Integer.TYPE, Short.TYPE, Boolean.TYPE, Boolean.TYPE});
            if (rgiStream != null) {
                mBar.invoke(dsiCtrl, new Object[] {
                    new Integer(5),
                    new Short((short) (bar >= 0 ? bar : 0)),
                    new Boolean(bar < 0),
                    new Boolean(true)
                });
            }

            /* Examine activeNaviFrameID:
             *  - When cluster is in MOST map (Frame 6) or Compass (Frame 7), stock
             *    CombiFrameStatusHandler.setActiveNaviFrame(6) and CommandTypeScreenUpdateNavi
             *    use request=1 for Frame 5 (RGI_EXT on HUD in background without stealing
             *    FocusLevel_1 from Frame 6 on the cluster).
             *  - Only use request=18 when Frame 5 itself is the active cluster frame. */
            int activeFrame = 6;
            int req5Before = -1;
            int req6Before = -1;
            int req7Before = -1;
            try {
                activeFrame = ((Integer) fsh.getClass().getMethod("getActiveNaviFrameID", new Class[0])
                        .invoke(fsh, new Object[0])).intValue();
                Method mGetReq = fsh.getClass().getMethod("getFrameStatusRequest", new Class[] {Integer.TYPE});
                req5Before = ((Integer) mGetReq.invoke(fsh, new Object[] {new Integer(5)})).intValue();
                req6Before = ((Integer) mGetReq.invoke(fsh, new Object[] {new Integer(6)})).intValue();
                req7Before = ((Integer) mGetReq.invoke(fsh, new Object[] {new Integer(7)})).intValue();
            } catch (Throwable ignored) {
            }
            /* If CombiFrameStatusHandler is still on Frame 7 (COMPASS), switch activeNaviFrameID
             * to Frame 6 (when MOST map is active) or Frame 5 so Frame 7 does not invalidate Frame 5. */
            if (activeFrame == 7) {
                try {
                    int targetFrame = (getView() == MAP) ? 6 : 5;
                    fsh.getClass().getMethod("setActiveNaviFrame", new Class[] {Integer.TYPE})
                            .invoke(fsh, new Object[] {new Integer(targetFrame)});
                    activeFrame = targetFrame;
                } catch (Throwable ignored) {
                }
            }
            int req = (activeFrame == 5) ? 18 : 1;
            try {
                /* Reset cached status for Frame 5 first so updateFrame(0, 5, req) always
                 * emits a DisplayRequest(FrameRequest(5, req)), matching stock
                 * CommandTypeScreenUpdateNavi(frameID=5, confirmFrameStatus=true). */
                fsh.getClass().getMethod("resetFrameStatus", new Class[] {Integer.TYPE})
                        .invoke(fsh, new Object[] {new Integer(5)});
            } catch (Throwable ignored) {
            }
            fsh.getClass().getMethod("updateFrame", new Class[] {Integer.TYPE, Integer.TYPE, Integer.TYPE})
                    .invoke(fsh, new Object[] {new Integer(0), new Integer(5), new Integer(req)});
            try {
                /* Also send FrameUpdate(5, 0) when updating an already-active Frame 5 */
                Class fuClass = Class.forName("org.dsi.ifc.ddp20.FrameUpdate");
                Object fu = fuClass.getConstructor(new Class[] {Integer.TYPE, Integer.TYPE})
                        .newInstance(new Object[] {new Integer(5), new Integer(0)});
                Object fuArr = Array.newInstance(fuClass, 1);
                Array.set(fuArr, 0, fu);
                Class urClass = Class.forName("org.dsi.ifc.ddp20.UpdateRequest");
                Object ur = urClass.getConstructor(new Class[] {Integer.TYPE, fuArr.getClass()})
                        .newInstance(new Object[] {new Integer(1), fuArr});
                dsiCtrl.getClass().getMethod("frameUpdate", new Class[] {urClass})
                        .invoke(dsiCtrl, new Object[] {ur});
            } catch (Throwable ignored) {
            }
            log(System.currentTimeMillis(), sb("pushHudFrame5: activeFrame=").append(activeFrame)
                    .append(" req=").append(req).append(" prevReq[5,6,7]=[").append(req5Before).append(',')
                    .append(req6Before).append(',').append(req7Before).append(']')
                    .append(" top=\"").append(topWithSign).append("\" dest=\"").append(destStr)
                    .append("\" bottom_len=").append(bottomStr.length()).append(" bar=").append(bar).toString());
            return true;
        } catch (Throwable t) {
            if (starting) note("pushHudFrame5 failed: ", t);
            return false;
        }
    }

    static boolean clearHudFrame5(Object cs) {
        if (cs == null) return false;
        try {
            Class strClass = "".getClass();
            Field fCombi = cs.getClass().getDeclaredField("combiService");
            fCombi.setAccessible(true);
            Object combi = fCombi.get(cs);
            if (combi == null) return false;

            Field fCq = combi.getClass().getDeclaredField("commandQueue");
            fCq.setAccessible(true);
            Object cq = fCq.get(combi);
            Field fFsh = combi.getClass().getDeclaredField("frameStatusHandler");
            fFsh.setAccessible(true);
            Object fsh = fFsh.get(combi);
            if (cq == null || fsh == null) return false;

            Object dsiCtrl = call(cq, "getDSIController");
            if (dsiCtrl == null) return false;

            Method mBar = dsiCtrl.getClass().getMethod("setDistanceBar",
                    new Class[] {Integer.TYPE, Short.TYPE, Boolean.TYPE, Boolean.TYPE});
            mBar.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 0), new Boolean(true), new Boolean(true)
            });

            Method mUpdTxt = dsiCtrl.getClass().getMethod("updateText",
                    new Class[] {Integer.TYPE, Short.TYPE, strClass, Short.TYPE, Boolean.TYPE});
            mUpdTxt.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 0), "", new Short((short) 0), new Boolean(true)
            });
            mUpdTxt.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 1), "", new Short((short) 0), new Boolean(true)
            });
            mUpdTxt.invoke(dsiCtrl, new Object[] {
                new Integer(5), new Short((short) 2), "", new Short((short) 0), new Boolean(true)
            });

            try {
                fsh.getClass().getMethod("resetFrameStatus", new Class[] {Integer.TYPE})
                        .invoke(fsh, new Object[] {new Integer(5)});
            } catch (Throwable ignored) {
            }
            fsh.getClass().getMethod("updateFrame", new Class[] {Integer.TYPE, Integer.TYPE, Integer.TYPE})
                    .invoke(fsh, new Object[] {new Integer(0), new Integer(5), new Integer(0)});

            try {
                Class.forName("de.audi.tghu.combi.ddp2.CombiApplicationStatusHandler")
                        .getMethod("setRGState", new Class[] {Integer.TYPE})
                        .invoke(null, new Object[] {new Integer(1)});
            } catch (Throwable ignored) {
            }
            try {
                dsiCtrl.getClass().getMethod("applicationNaviUpdate", new Class[] {Integer.TYPE, Integer.TYPE})
                        .invoke(dsiCtrl, new Object[] {new Integer(3), new Integer(1)});
            } catch (Throwable ignored) {
            }
            return true;
        } catch (Throwable t) {
            return false;
        }
    }

    private static void updateMetricMeters(Object cs, String fieldName, int meters) {
        try {
            Field f = cs.getClass().getDeclaredField(fieldName);
            f.setAccessible(true);
            Object metric = f.get(cs);
            if (metric != null) {
                metric.getClass().getMethod("setValue", new Class[] {Float.TYPE})
                        .invoke(metric, new Object[] {new Float(((float) meters) / 1000.0f)});
            }
        } catch (Throwable ignored) {
        }
    }

    private void stopRgd(long now, String why) {
        boolean wasStock = rgdUsingStockPath;
        rgdActive = false;
        rgdTornPolls = 0;
        arrivalRefused = false;
        hudPending = 0;
        stopPending = true;
        stopWasStock = wasStock;
        clearTries = 0;
        stockFrame5Verified = false;
        rgdZeroSince = 0L;
        rgdRerouteHeld = false;
        lastActiveRouteState = 0;
        sawCarplayCockpitDuringRgd = false;
        sawSupervisorDuringRgd = false;
        sawDsiCarplayDuringRgd = false;
        lastMainElem = -1;
        lastDir = -1;
        lastRgiStr = "";
        lastDistM = -1;
        lastBar = -2;
        lastDestDistM = -1;
        lastRemMin = -1L;
        lastArriveMin = -1;
        lastTurnStreet = "";
        lastCurrentStreet = "";
        lastExitInfo = "";
        log(now, sb("RGD inactive [").append(wasStock ? "stock" : "direct").append("] (").append(why)
                .append("): clearing HUD/cluster route guidance").toString());
        clearRgd(now);
    }

    /* What could not be cleared is still marked, and the next poll tries that again,
     * unless the car's own route has started by then: that one writes over it. */
    private void clearRgd(long now) {
        try {
            Object cs = call(nav(), "getClusterService");
            if (cs == null) {
                return;
            }
            if (ownRouteGuides()) {
                /* The arrival time in the cockpit is the car's own by now. */
                arrivalInTab = false;
                stockArrival = -1;
                directArrivalSet = false;
                if (clearTries > 0) {
                    stopPending = false;
                    return;
                }
            }
            if (stopPending) {
                try {
                    Class dtnmClass = Class.forName("org.dsi.ifc.navigation.DistanceToNextManeuver");
                    Object zeroDtnm = dtnmClass.getConstructor(
                            new Class[] {Boolean.TYPE, Integer.TYPE, Boolean.TYPE, Integer.TYPE})
                            .newInstance(new Object[] {
                                new Boolean(false), new Integer(0), new Boolean(false), new Integer(0)
                            });
                    Object dsiResp = Class.forName("de.audi.tghu.navi.app.command.DSIResponseContainer")
                            .getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
                    dsiResp.getClass().getMethod("setDistanceToNextManeuver", new Class[] {dtnmClass})
                            .invoke(dsiResp, new Object[] {zeroDtnm});
                } catch (Throwable ignored) {
                }
                try {
                    Class rieClass = Class.forName("org.dsi.ifc.komoview.RouteInfoElement");
                    Object emptyArr = Array.newInstance(rieClass, 0);
                    cs.getClass().getMethod("setRouteInfo", new Class[] {emptyArr.getClass()})
                            .invoke(cs, new Object[] {emptyArr});
                } catch (Throwable ignored) {
                }
            }
            showArrivalTab(now, cs, -1);
            if (stockArrival >= 0 || directArrivalSet) {
                try {
                    updateArrivalTime(cs, -1);
                    stockArrival = -1;
                    directArrivalSet = false;
                } catch (Throwable ignored) {
                }
            }
            if (!stopPending) {
                return;
            }
            if (stopWasStock) {
                cs.getClass().getMethod("updateRgActive", new Class[] {Boolean.TYPE})
                        .invoke(cs, new Object[] {new Boolean(false)});
                stopPending = false;
                if (carplayOnCockpit() && getView() != MAP) {
                    try {
                        setView(MAP);
                        streetView(false);
                        switchViewMode(MAP);
                    } catch (Throwable ignored) {
                    }
                }
            } else {
                try {
                    Field fRg = cs.getClass().getDeclaredField("rgActive");
                    fRg.setAccessible(true);
                    fRg.setBoolean(cs, false);
                } catch (Throwable ignored) {
                }
                try {
                    Field fRgiValid = cs.getClass().getDeclaredField("rgiDataValid");
                    fRgiValid.setAccessible(true);
                    fRgiValid.setBoolean(cs, false);
                } catch (Throwable ignored) {
                }
                try {
                    Method mDef = cs.getClass().getDeclaredMethod("setDefaultValues", new Class[0]);
                    mDef.setAccessible(true);
                    mDef.invoke(cs, new Object[0]);
                } catch (Throwable ignored) {
                }
                stopPending = !clearHudFrame5(cs);
            }
        } catch (Throwable t) {
            if (clearTries == 0) note("stopRgd failed: ", t);
        }
    }

    private static String formatClusterDistance(Object cs, String fieldName, int meters, boolean present) {
        if (!present || meters < 0) {
            return "";
        }
        try {
            Field f = cs.getClass().getDeclaredField(fieldName);
            f.setAccessible(true);
            Object metric = f.get(cs);
            if (metric != null) {
                metric.getClass().getMethod("setValue", new Class[] {Float.TYPE})
                        .invoke(metric, new Object[] {new Float(((float) meters) / 1000.0f)});
                int mode = "distanceToDestination".equals(fieldName) ? 1 : 5;
                Object formatted = metric.getClass().getMethod("formatByMode", new Class[] {Integer.TYPE})
                        .invoke(metric, new Object[] {new Integer(mode)});
                if (formatted != null) {
                    return formatted.toString();
                }
            }
        } catch (Throwable ignored) {
        }
        if (meters >= 1000) {
            int km10 = (meters + 50) / 100;
            return new StringBuffer(8).append(km10 / 10).append('.').append(km10 % 10).append(" km").toString();
        }
        return new StringBuffer(8).append(meters).append(" m").toString();
    }

    private void observeNativeRgi(long now) {
        try {
            Object dsiResp = Class.forName("de.audi.tghu.navi.app.command.DSIResponseContainer")
                    .getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
            short[] rgi = (short[]) call(dsiResp, "getRGIString");
            if (rgi == null || rgi.length == 0) {
                return;
            }
            StringBuffer sb = new StringBuffer(96);
            for (int i = 0; i < rgi.length; i++) {
                if (i > 0) sb.append(',');
                sb.append((int) (rgi[i] & 0xFFFF));
            }
            String s = sb.toString();
            if (!s.equals(lastNativeRgi)) {
                lastNativeRgi = s;
                log(now, sb("native RGIString=[").append(s).append(']').toString());
            }
        } catch (Throwable ignored) {
        }
    }

    /* ---- state file parsing helpers ------------------------------------ */

    private static String readFileText(File f, int maxBytes) {
        FileInputStream in = null;
        try {
            byte[] b = new byte[maxBytes];
            in = new FileInputStream(f);
            int total = 0;
            while (total < b.length) {
                int n = in.read(b, total, b.length - total);
                if (n <= 0) break;
                total += n;
            }
            return total > 0 ? new String(b, 0, total) : "";
        } catch (Throwable t) {
            return null;
        } finally {
            if (in != null) {
                try {
                    in.close();
                } catch (Throwable ignored) {
                }
            }
        }
    }

    private static String parseStrProp(String text, String key) {
        String prefix = sb(key).append('=').toString();
        int start = 0;
        int len = text.length();
        while (start < len) {
            int end = text.indexOf('\n', start);
            if (end < 0) end = len;
            if (end - start >= prefix.length() && text.startsWith(prefix, start)) {
                String val = text.substring(start + prefix.length(), end);
                if (val.endsWith("\r")) {
                    val = val.substring(0, val.length() - 1);
                }
                return val;
            }
            start = end + 1;
        }
        return "";
    }

    private static int parseIntProp(String text, String key, int defVal) {
        String s = parseStrProp(text, key);
        if (s.length() == 0) return defVal;
        try {
            return Integer.parseInt(s);
        } catch (Throwable t) {
            return defVal;
        }
    }

    /* end=<n> from the last line of text (which ends in '\n'), or -2. */
    private static int lastLineEnd(String text) {
        int stop = text.length() - 1;
        if (stop < 0 || text.charAt(stop) != '\n') {
            return -2;
        }
        int start = text.lastIndexOf('\n', stop - 1) + 1;
        if (!text.startsWith("end=", start)) {
            return -2;
        }
        try {
            return Integer.parseInt(text.substring(start + 4, stop));
        } catch (Throwable t) {
            return -2;
        }
    }

    private static long parseLongProp(String text, String key, long defVal) {
        String s = parseStrProp(text, key);
        if (s.length() == 0) return defVal;
        try {
            return Long.parseLong(s);
        } catch (Throwable t) {
            return defVal;
        }
    }

    private static int[] parseIntListProp(String text, String key) {
        String s = parseStrProp(text, key).trim();
        if (s.length() == 0) return new int[0];
        int count = 1;
        for (int i = 0; i < s.length(); i++) {
            if (s.charAt(i) == ',') count++;
        }
        int[] tmp = new int[count];
        int n = 0;
        int start = 0;
        while (start <= s.length()) {
            int comma = s.indexOf(',', start);
            String part = (comma < 0) ? s.substring(start).trim() : s.substring(start, comma).trim();
            if (part.length() > 0) {
                try {
                    tmp[n++] = Integer.parseInt(part);
                } catch (Throwable ignored) {
                }
            }
            if (comma < 0) break;
            start = comma + 1;
        }
        if (n == tmp.length) return tmp;
        int[] out = new int[n];
        for (int i = 0; i < n; i++) out[i] = tmp[i];
        return out;
    }

    private static String parseConfProp(String text, String key) {
        int start = 0;
        int len = text.length();
        String result = "";
        while (start < len) {
            int end = text.indexOf('\n', start);
            if (end < 0) end = len;
            String line = text.substring(start, end).trim();
            if (line.length() > 0 && line.charAt(0) != '#') {
                int eq = line.indexOf('=');
                if (eq > 0 && line.substring(0, eq).trim().equals(key)) {
                    result = line.substring(eq + 1).trim();
                }
            }
            start = end + 1;
        }
        return result;
    }

    private static String formatShortArray(short[] a) {
        if (a == null) return "[]";
        StringBuffer sb = new StringBuffer(32);
        sb.append('[');
        for (int i = 0; i < a.length; i++) {
            if (i > 0) sb.append(',');
            sb.append((int) a[i]);
        }
        sb.append(']');
        return sb.toString();
    }

    /* ---- stock access, by reflection ---------------------------------- */

    private static Object nav() throws Exception {
        return Class.forName("de.audi.tghu.navi.app.Navigation")
                .getMethod("getInstance", new Class[0]).invoke(null, new Object[0]);
    }

    private static Object call(Object o, String name) throws Exception {
        return o.getClass().getMethod(name, new Class[0]).invoke(o, new Object[0]);
    }

    private static Object viewModel() throws Exception {
        Object fw = Class.forName("de.audi.tghu.navi.app.Navigation")
                .getMethod("getFramework", new Class[0]).invoke(null, new Object[0]);
        Object sys = Class.forName("de.audi.atip.base.IFrameworkAccess")
                .getMethod("getSysApp", new Class[0]).invoke(fw, new Object[0]);
        return Class.forName("de.audi.atip.sysapp.ISysApp")
                .getMethod("getChoiceModelApp", new Class[] {Integer.TYPE})
                .invoke(sys, new Object[] {new Integer(51)});
    }

    private static int getView() {
        try {
            Object m = viewModel();
            return ((Integer) Class.forName("de.audi.atip.hmi.modelaccess.ChoiceModelApp")
                    .getMethod("getValue", new Class[0]).invoke(m, new Object[0])).intValue();
        } catch (Throwable t) {
            return -1;
        }
    }

    private static void setView(int v) throws Exception {
        Object m = viewModel();
        Class.forName("de.audi.atip.hmi.modelaccess.ChoiceModelApp")
                .getMethod("setValue", new Class[] {Integer.TYPE}).invoke(m, new Object[] {new Integer(v)});
    }

    private static void switchViewMode(int v) throws Exception {
        Object g = call(nav(), "getGfxStreamController");
        g.getClass().getMethod("switchViewMode", new Class[] {Integer.TYPE}).invoke(g, new Object[] {new Integer(v)});
    }

    private static String status() {
        try {
            return (String) call(call(nav(), "getGfxStreamController"), "printGfxStreamStatus");
        } catch (Throwable t) {
            return "";
        }
    }

    private static boolean onMap() {
        return getView() == MAP && status().indexOf("currentViewMode = MAP") >= 0;
    }

    private static void streetView(boolean on) {
        try {
            Object ri = call(call(call(nav(), "getMapInterface"), "getMap"), "getRouteInfo");
            ri.getClass().getMethod("setKombiStreetViewSelected", new Class[] {Boolean.TYPE})
                    .invoke(ri, new Object[] {new Boolean(on)});
        } catch (Throwable ignored) {
        }
    }

    private static int sysConst(int i) {
        try {
            return ((Integer) Class.forName("de.audi.atip.sysapp.SysConst")
                    .getMethod("getSysConst", new Class[] {Integer.TYPE})
                    .invoke(null, new Object[] {new Integer(i)})).intValue();
        } catch (Throwable t) {
            return -1;
        }
    }

    private static String viewName(int v) {
        switch (v) {
            case 0: return "WAITING";
            case 1: return "RGI";
            case 2: return "MAP";
            case 3: return "KDK";
            case 4: return "COMPASS";
            default: return String.valueOf(v);
        }
    }

    /* ---- CarPlay state files & session liveness ------------------------ */

    private static boolean isWriterPidAlive(int pid) {
        if (pid <= 0) {
            return false;
        }
        String root = procRoot;
        if (root == null || root.length() == 0) {
            return false;
        }
        File procDir = new File(root);
        if (!procDir.isDirectory()) {
            return false;
        }
        return new File(procDir, String.valueOf(pid)).exists();
    }

    private static boolean isWriterPidDead(int pid) {
        if (pid <= 0) {
            return false;
        }
        String root = procRoot;
        if (root == null || root.length() == 0) {
            return false;
        }
        File procDir = new File(root);
        if (!procDir.isDirectory()) {
            return false;
        }
        return !new File(procDir, String.valueOf(pid)).exists();
    }

    /**
     * Checks OSGi BundleContext for org.dsi.ifc.carplay.DSICarplay registration:
     *   1 = registered (CarPlay session connected)
     *   0 = BundleContext reachable and DSICarplay unregistered (disconnected)
     *  -1 = BundleContext unavailable (e.g. stand-in test environment)
     */
    private static int dsiCarplayState() {
        try {
            Object fw = Class.forName("de.audi.tghu.navi.app.Navigation")
                    .getMethod("getFramework", new Class[0]).invoke(null, new Object[0]);
            if (fw == null) return -1;
            Object bc = Class.forName("de.audi.atip.base.IFrameworkAccess")
                    .getMethod("getBundleCxt", new Class[0]).invoke(fw, new Object[0]);
            if (bc == null) return -1;
            Object ref = Class.forName("org.osgi.framework.BundleContext")
                    .getMethod("getServiceReference", new Class[] {"".getClass()})
                    .invoke(bc, new Object[] {"org.dsi.ifc.carplay.DSICarplay"});
            return ref != null ? 1 : 0;
        } catch (Throwable t) {
            return -1;
        }
    }

    private static boolean carplayOnCockpit() {
        if (!new File(SUPERVISOR).exists()) {
            return false;
        }
        FileInputStream in = null;
        try {
            byte[] b = new byte[16];
            in = new FileInputStream(STATE);
            int n = in.read(b);
            return n >= 9 && new String(b, 0, 9).equals("streaming");
        } catch (Throwable t) {
            return false;
        } finally {
            if (in != null) {
                try {
                    in.close();
                } catch (Throwable ignored) {
                }
            }
        }
    }

    private static boolean stateChangedRecently() {
        File f = new File(STATE);
        if (!f.exists()) {
            return false;
        }
        long d = System.currentTimeMillis() - f.lastModified();
        if (d < 0) {
            d = -d;
        }
        return d < GRACE_MS;
    }

    /* ---- log ------------------------------------------------------------ */

    private static void logStatus() {
        String s = status().replace('\n', ' ').replace('\r', ' ').trim();
        logText(new StringBuffer(s.length() + 32).append(System.currentTimeMillis())
                .append(" view=").append(viewName(getView())).append(' ').append(s).toString());
    }

    private static void log(long now, String what) {
        logText(new StringBuffer(what.length() + 24).append(now).append(' ').append(what).toString());
    }

    /*
     * Text is joined with StringBuffer, never "+": a javac newer than 8 turns
     * "+" into StringBuilder, which the unit's J9 does not have.
     */
    private static StringBuffer sb(String s) {
        return new StringBuffer(s);
    }

    private static void note(String what, Throwable t) {
        Throwable c = t;
        if (t instanceof java.lang.reflect.InvocationTargetException) {
            Throwable x = ((java.lang.reflect.InvocationTargetException) t).getTargetException();
            if (x != null) {
                c = x;
            }
        }
        logText(new StringBuffer(96).append(System.currentTimeMillis()).append(' ').append(what)
                .append(String.valueOf(c)).toString());
    }

    private static void logText(String line) {
        FileOutputStream out = null;
        try {
            synchronized (LOCK) {
                File f = new File(LOG);
                StringBuffer s = new StringBuffer(line.length() + 64);
                if (!announced) {
                    announced = true;
                    s.append("cockpit graphics guard active (mib-cluster-map)\n");
                }
                s.append(line).append('\n');
                out = new FileOutputStream(LOG, f.length() < LOG_MAX);
                out.write(s.toString().getBytes());
            }
        } catch (Throwable ignored) {
        } finally {
            if (out != null) {
                try {
                    out.close();
                } catch (Throwable ignored) {
                }
            }
        }
    }
}
