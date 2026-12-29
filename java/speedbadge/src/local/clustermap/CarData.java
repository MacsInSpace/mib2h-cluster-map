package local.clustermap;

import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;

/**
 * mib-cluster-map: the car's own values for "Car data" over the cockpit map
 * (player/car_data.h): the consumption right now for the bar, the average
 * since the start as the cockpit's trip computer has it (FuelNow's own until
 * the car gives it), and the altitude.
 *
 * From the services the stock HMI reads for its Car menu and Audi's tablet
 * data, each through a Proxy of the train's own listener interface (as
 * CarClock):
 *   DSICarVehicleStates 14 (high-frequency data) and 17 (the maxima);
 *   DSICarKombi 6 (consumption right now), 11 (short-term average: since the
 *     start; an A6 C7.5 gives it only once it has driven, 2026-12-27), 14 (the
 *     long-term average, sent at once: only its unit, l/100 km or mpg, is
 *     used), 49 and 53 (the consumption chart, for a car that leaves 6 empty
 *     or stops sending it: FuelNow);
 *   DSINavigation 28 (the car's position). Only its height is read: never
 *     read or log where the car is.
 *
 * The bar (CLUSTERMAP_CAR_DATA_BAR): auto or consumption = the consumption
 * right now; boost, power or torque asks for that one; off for no bar. That
 * the interface has a value does not mean the car fills it, so boost, power
 * and torque count only once they were seen to change. The pressure's unit is
 * not documented: it is told from the size of the number (bar, kPa or mbar)
 * and logged once.
 *
 * STATE is one line of whole numbers, written in place (/tmp cannot rename on
 * the units), the same number first and last so a half-written one is seen:
 *   seq kind value full consumption consumptionUnit altitude seq
 * kind 0 none, 1 boost (1/100 bar), 2 boost (percent), 3 power (kW), 4 torque
 * (Nm), 5 consumption right now (l/100 km in tenths), 6 the same while standing
 * (litres an hour in tenths), 7 as 5 but only estimated, nothing measured yet;
 * full = the bar's end (consumption: the highest of the last 2 minutes that
 * lasted 5 seconds, 20 to 40); consumption in tenths; altitude in metres, in
 * steps of ALT_STEP; NONE = not known.
 * Written when it changes, at most every TICK_MS, and every BEAT_MS anyway.
 *
 * Only while CLUSTERMAP_CAR_DATA=1; off, it takes the subscriptions back and
 * removes STATE. Log: LOG, capped at LOG_MAX. What the chart sent and what was
 * made of it, with the speed, twice a second, is in it only with
 * CLUSTERMAP_CAR_DATA_LOG=1: people post their logs.
 */
public final class CarData implements InvocationHandler, Runnable {
    private static final String STATE = System.getProperty("clustermap.cardata.state",
            "/tmp/clustermap-cardata.state");
    private static final String LOG = System.getProperty("clustermap.cardata.log",
            "/tmp/clustermap-cardata.log");
    private static final int LP100KM = 0, KMPL = 1, LPH = 2, MPG_UK = 3, MPG_US = 4, GPH = 5, MPG_USE = 25;  // CarConstants CONSUMPTIONUNIT_*
    private static final long SENT_MS = 10000L;         // the car's own consumption right now gone for so long: the chart's
    private static final long LOG_MAX = 1048576L, CONF_MS = 10000L, TICK_MS = 100L, BEAT_MS = 2000L, NOW_LOG_MS = 2000L;
    static final int NONE = -99999;
    static final int BOOST = 1, BOOST_PERCENT = 2, POWER = 3, TORQUE = 4, NOW = 5, HOUR = 6, ABOUT = 7;
    private static final String[] KINDS = {"none", "boost (bar)", "boost (percent)", "power (kW)", "torque (Nm)",
            "consumption right now", "consumption right now", "consumption right now"};
    private static final int VALID = 1;
    private static final int NOW_FULL = 200, NOW_MOST = 400;    // the bar's end: 20 l/100 km, at most 40
    private static final long PART_MS = 10000L, STORED_MS = 5000L, HELD_MS = 5000L;     // the highest of each 10 s, for the last 2 minutes; only what lasted HELD_MS
    private static final int ALT_STEP = 5, ALT_HOLD = 4;
    private static final String[] DSI = {"org.dsi.ifc.carvehiclestates.DSICarVehicleStates",
            "org.dsi.ifc.carkombi.DSICarKombi", "org.dsi.ifc.navigation.DSINavigation"};
    private static final int[][] ATTRS = {{14, 17}, {6, 11, 14, 49, 53}, {28}};
    private static final Object LOCK = new Object(), FILE = new Object();
    private static Thread worker;
    private static long t0;

    private final Object[] dsi = new Object[DSI.length], listener = new Object[DSI.length];
    private final boolean[] failed = new boolean[DSI.length];
    private boolean unread;
    private String want = "auto";       // CLUSTERMAP_CAR_DATA_BAR
    private volatile boolean detail;    // CLUSTERMAP_CAR_DATA_LOG

    /* Under this: what the car said last. */
    private final float[] value = new float[5], firstRaw = new float[5], high = new float[5], max = new float[5];
    private final boolean[] known = new boolean[5], moved = new boolean[5];
    private float absLow = Float.MAX_VALUE;
    private boolean engineSeen;
    private int consumption = NONE, consumptionUnit = NONE, altitude = NONE;
    private boolean heightSeen, heights;
    private FuelNow chart = new FuelNow();
    private boolean hundredths, parts;  // how the chart's numbers are meant
    private float chartRaw = -1f;
    private int chartState = NONE;
    private long askedAt;               // when the chart was subscribed to; 0 once its last bar has come
    private boolean sent, nowKnown;    // sent: the car itself says what it uses right now
    private int sentNow = NONE, sentFirst = NONE;
    private boolean sentMoved, mph;     // sentMoved: it was seen to change
    private long sentAt;                // when sentNow was known last
    private boolean sentHour;
    private int[] top = new int[12];
    private final long[] topAt = new long[top.length];
    private int endNow = NONE;
    private final int[] least = new int[(int) (HELD_MS / 1000L)];   // the lowest in each of the last seconds
    private final long[] leastAt = new long[least.length];
    private long nowLogAt;
    private int kind;

    private int seq;
    private String written = "";
    private long writtenAt;

    CarData() {
    }

    /** From ClusterMapStart.jar, once per start; only the first call counts. */
    public static void start() {
        try {
            synchronized (LOCK) {
                if (worker != null) {
                    return;
                }
                worker = new Thread(new CarData(), "ClusterMapCarData");
                worker.setDaemon(true);
                worker.setPriority(Thread.MIN_PRIORITY);
                worker.start();
            }
        } catch (Throwable t) {
            log(SpeedBadge.cat("start failed: ", t));
        }
    }

    public void run() {
        boolean on = false;
        long confAt = 0;
        while (true) {
            long pause = CONF_MS;
            try {
                long now = System.currentTimeMillis();
                if (confAt == 0 || now - confAt >= CONF_MS || now < confAt) {
                    confAt = now;
                    String conf = SpeedBadge.conf();
                    boolean w = SpeedBadge.has(conf, "CLUSTERMAP_CAR_DATA=1");
                    want = setting(conf);
                    detail = SpeedBadge.has(conf, "CLUSTERMAP_CAR_DATA_LOG=1");
                    if (w != on) {
                        if (w && t0 == 0) t0 = now;
                        log(w ? SpeedBadge.cat("car data: on, bar setting ", want) : "car data: off");
                        on = w;
                        if (!w) unsubscribe();
                    }
                    for (int i = 0; on && i < DSI.length; i++) {
                        if (dsi[i] == null) subscribe(i);   // not up yet: asked again
                    }
                }
                if (on) {
                    pause = TICK_MS;
                    write(now);
                }
            } catch (Throwable t) {
                log(SpeedBadge.cat("round failed: ", t));
                pause = CONF_MS;
            }
            try {
                Thread.sleep(pause);
            } catch (Throwable ignored) {
            }
        }
    }

    private static String setting(String conf) {
        String[] all = {"boost", "power", "torque", "off"};
        for (int i = 0; i < all.length; i++) {
            if (SpeedBadge.has(conf, new StringBuffer("CLUSTERMAP_CAR_DATA_BAR=").append(all[i]).toString())) {
                return all[i];
            }
        }
        return "auto";
    }

    // ------------------------------------------------------------ subscribing

    private void subscribe(int i) {
        try {
            Object d = SpeedBadge.service(DSI[i]);
            if (d == null) {
                return;
            }
            if (listener[i] == null) {
                Class l = Class.forName(new StringBuffer(DSI[i]).append("Listener").toString());
                listener[i] = Proxy.newProxyInstance(l.getClassLoader(), new Class[] {l}, this);
            }
            dsi[i] = d;
            if (i == 1) askedAt = System.currentTimeMillis();
            notification("setNotification", i);
            log(SpeedBadge.cat("subscribed on ", d.getClass().getName()));
        } catch (Throwable t) {
            if (!failed[i]) log(new StringBuffer("could not subscribe to ").append(DSI[i]).append(": ").append(t)
                    .toString());
            failed[i] = true;
        }
    }

    private void unsubscribe() {
        for (int i = 0; i < DSI.length; i++) {
            if (dsi[i] == null) continue;
            try {
                notification("clearNotification", i);
            } catch (Throwable t) {
                log(SpeedBadge.cat("could not unsubscribe: ", t));
            }
            dsi[i] = null;
        }
        synchronized (this) {
            for (int k = 0; k < known.length; k++) known[k] = moved[k] = false;
            for (int k = 0; k < max.length; k++) max[k] = 0f;
            absLow = Float.MAX_VALUE;
            engineSeen = false;
            consumption = consumptionUnit = altitude = sentNow = sentFirst = NONE;
            sentHour = sentMoved = mph = false;
            heightSeen = heights = sent = nowKnown = hundredths = parts = false;
            chartRaw = -1f;
            chart = new FuelNow();
            top = new int[top.length];
            kind = 0;
        }
        written = "";
        new File(STATE).delete();
    }

    private void notification(String call, int i) throws Exception {
        Class base = Class.forName("org.dsi.ifc.base.DSIBase");
        Method m = base.getMethod(call, new Class[] {Integer.TYPE, Class.forName("org.dsi.ifc.base.DSIListener")});
        for (int k = 0; k < ATTRS[i].length; k++) {
            m.invoke(dsi[i], new Object[] {new Integer(ATTRS[i][k]), listener[i]});
        }
    }

    // ------------------------------------------------------------ from the car

    public Object invoke(Object proxy, Method method, Object[] args) throws Throwable {
        String name = method.getName();
        int n = args == null ? 0 : args.length;
        if ("equals".equals(name) && n == 1) {
            return new Boolean(proxy == args[0]);
        }
        if ("hashCode".equals(name) && n == 0) {
            return new Integer(System.identityHashCode(proxy));
        }
        if ("toString".equals(name) && n == 0) {
            return "CarData";
        }
        if (n != 2 || !(args[1] instanceof Integer)) {
            return null;
        }
        boolean ok = args[0] != null && ((Integer) args[1]).intValue() == VALID;
        try {
            if ("updateDynamicVehicleInfoHighFrequent".equals(name)) {
                if (ok) fast(args[0]);
            } else if ("updateSemiStaticVehicleData".equals(name)) {
                if (ok) maxima(args[0]);
            } else if ("updateBCShortTermAverageConsumption1".equals(name)) {
                trip(args[0], ok);
            } else if ("updateBCLongTermAverageConsumption1".equals(name)) {
                if (ok) unit(args[0]);
            } else if ("updateBCCurrentConsumption1".equals(name)) {
                current(args[0], ok);
            } else if ("updateBCStatisticsTimeCurrentPeriodAC1".equals(name)) {
                if (ok) chart(args[0]);
            } else if ("updateBCStatisticsTimeAC1".equals(name)) {
                finished(args[0]);
            } else if ("updateSoPosPosition".equals(name)) {
                height(ok ? Math.round(number(args[0], "height")) : NONE);
            }
        } catch (Throwable t) {
            if (!unread) log(new StringBuffer(name).append(" not read: ").append(t).toString());
            unread = true;
        }
        return null;
    }

    /* A bar of the chart is finished. The first one after subscribing is only the
       last one the car has kept: when it finished is not known. */
    private void finished(Object o) throws Exception {
        long now = System.currentTimeMillis(), asked = askedAt;
        askedAt = 0;
        boolean stored = asked != 0 && now >= asked && now - asked < STORED_MS;
        Object a = o == null ? null : o.getClass().getField("averageConsumption").get(o);
        Object n = o == null ? null : o.getClass().getField("valueCounter").get(o);
        float whole = a == null ? -1f : chartLitres(a);
        if (stored) chart.last(whole);
        else chart.bar(whole, now);
        log(new StringBuffer(80).append(stored ? "chart: the last bar" : "chart: a bar finished").append(a == null ? "" :
                new StringBuffer(48).append(", ").append(number(a, "consumptionValue")).append(" unit ")
                .append((int) number(a, "consumptionUnit")).append(" state ").append((int) number(a, "state")).toString())
                .append(n == null ? "" : new StringBuffer(16).append(", bar ").append((int) number(n, "value")).toString())
                .toString());
    }

    private static float number(Object o, String field) throws Exception {
        return ((Number) o.getClass().getField(field).get(o)).floatValue();
    }

    private void fast(Object d) throws Exception {
        float abs = number(d, "absChargingAirPressure");
        int rel = (int) number(d, "relChargingAirPressure") & 255;
        float rpm = number(d, "engineSpeed");
        Object v = d.getClass().getField("vehicleSpeed").get(d);
        float speed = v != null && (int) number(v, "speedValueState") == VALID ? number(v, "speedValue") : 0f;
        boolean miles = v != null && (int) number(v, "speedUnit") == 1;             // CarConstants SPEEDUNIT_MPH
        if (miles) speed *= 1.609344f;
        chart.speed(speed, System.currentTimeMillis());
        float power = number(d, "currentOutputPower"), torque = number(d, "currentTorque");
        synchronized (this) {
            mph = miles;
            float bar = bar(abs);
            if (bar >= 0f) {
                /* With the engine running, absolute pressure never goes far
                   under 1 bar on a turbo; a value that does is already over
                   the outside air. Before that a 0 can mean "not known". */
                if (rpm > 500f) engineSeen = true;
                if ((engineSeen ? rpm > 500f : bar > 0f) && bar < absLow) absLow = bar;
                see(BOOST, absLow < 0.5f ? bar : Math.max(0f, bar - 1f), abs);
            }
            if (rel <= 200) see(BOOST_PERCENT, rel, rel);
            if (power > -500f && power < 1500f) see(POWER, Math.max(0f, power), power);
            if (torque > -1000f && torque < 3000f) see(TORQUE, Math.max(0f, torque), torque);
        }
    }

    /* A pressure in bar from bar, kPa or mbar; -1 for no pressure. */
    static float bar(float p) {
        if (!(p >= 0f)) return -1f;             // NaN too
        if (p <= 6f) return p;
        if (p >= 20f && p <= 600f) return p / 100f;
        if (p > 600f && p <= 6000f) return p / 1000f;
        return -1f;
    }

    /* Value v of kind k; one whose raw number never changes is not sent for real. */
    private void see(int k, float v, float raw) {
        if (!known[k]) {
            known[k] = true;
            firstRaw[k] = raw;
            high[k] = v;
        }
        high[k] = Math.max(high[k], v);
        value[k] = v;
        if (!moved[k] && raw != firstRaw[k]) {
            moved[k] = true;
            log(new StringBuffer(80).append("the car sends ").append(KINDS[k]).append(": ").append(v)
                    .append(" (as sent ").append(raw).append(", before ").append(firstRaw[k]).append(')').toString());
        }
    }

    private void maxima(Object d) throws Exception {
        float p = bar(number(d, "maxChargingAirPressure"));
        float w = number(d, "maxOutputPower"), t = number(d, "maxTorque");
        synchronized (this) {
            if (p >= 1.2f && p <= 5f) max[BOOST] = p;
            if (w >= 40f && w <= 800f) max[POWER] = w;
            if (t >= 80f && t <= 1500f) max[TORQUE] = t;
        }
        log(new StringBuffer(96).append("maxima: boost ").append(p).append(" bar, power ").append(w)
                .append(", torque ").append(t).toString());
    }

    private void trip(Object o, boolean ok) throws Exception {
        float v = ok ? number(o, "consumptionValue") : 0f;
        int u = ok ? (int) number(o, "consumptionUnit") : 0;
        boolean good = ok && (int) number(o, "state") == VALID && v > -100f && v < 1000f;
        synchronized (this) {
            boolean first = good && consumption == NONE;
            consumption = good ? Math.round(v * 10f) : NONE;
            if (good) consumptionUnit = u;      // kept while there is no average, or the unit would change on the way
            if (!first) return;
        }
        log(new StringBuffer(80).append("consumption since the start ").append(v).append(", unit ").append(u).toString());
    }

    /* The unit the car uses, from an average it has at once. */
    private void unit(Object o) throws Exception {
        if ((int) number(o, "state") != VALID) return;
        int u = (int) number(o, "consumptionUnit");
        synchronized (this) {
            if (consumption == NONE) consumptionUnit = u;
        }
    }

    /* l/100 km is this divided by a value in such a unit; 0 for one that is not a distance for the fuel. */
    private static float far(int unit) {
        return unit == KMPL ? 100f : unit == MPG_UK ? 282.481f : unit == MPG_US || unit == MPG_USE ? 235.215f : 0f;
    }

    /* l/100 km from the trip computer's object; -1 when it has none. */
    private static float litres(Object o) throws Exception {
        float v = number(o, "consumptionValue");
        if ((int) number(o, "state") != VALID || !(v >= 0f)) return -1f;
        int u = (int) number(o, "consumptionUnit");
        if (u == LP100KM) return v;
        return far(u) > 0f && v > 0f ? far(u) / v : -1f;    // else per hour, or another fuel
    }

    /* One value that never changes is not sent for real, as with the boost: then the chart's
       counts, on a car that has one (used()). */
    private void current(Object o, boolean ok) throws Exception {
        float v = ok ? litres(o) : -1f;
        int u = ok ? (int) number(o, "consumptionUnit") : NONE;
        synchronized (this) {
            sentHour = ok && (u == LPH || u == GPH) && (int) number(o, "state") == VALID;
            if (sentHour) v = number(o, "consumptionValue") * (u == LPH ? 1f : gallon());
            if (sentNow != NONE) sentAt = System.currentTimeMillis();
            sentNow = !(v >= 0f) ? NONE : Math.round(Math.min(99.9f, v) * 10f);
            if (sentNow == NONE) return;
            if (sentFirst == NONE) sentFirst = sentNow;
            if (sentNow != sentFirst) sentMoved = true;
            if (sent) return;
            sent = true;
        }
        log(SpeedBadge.cat("the car sends its consumption right now: ", new Float(v)));
    }

    /* Litres, as the player takes them out again. */
    private float gallon() {
        return consumptionUnit == MPG_UK ? 4.54609f : 3.78541f;
    }

    /* Whether the consumption right now is the car's own, not the chart's. */
    private boolean own(long now) {
        return sent && (!chart.sent() || sentMoved && (sentNow != NONE || now - sentAt < SENT_MS && now >= sentAt));
    }

    /* An A6 C7.5 says km/l and sends l/100 km in hundredths: 1915 at 19 (2026-12-28).
       A car that means km/l has parts of a whole in it sooner or later. */
    private synchronized float chartLitres(Object o) throws Exception {
        float raw = number(o, "consumptionValue");
        int state = (int) number(o, "state"), unit = (int) number(o, "consumptionUnit");
        if (raw != Math.rint(raw)) parts = true;
        else if (raw >= 100f && unit == 1 && state == VALID) hundredths = true;
        return hundredths && !parts && unit == 1 ? (state == VALID && raw >= 0f ? raw / 100f : -1f) : litres(o);
    }

    private void chart(Object o) throws Exception {
        float raw = number(o, "consumptionValue"), v = chartLitres(o);
        int state = (int) number(o, "state"), unit = (int) number(o, "consumptionUnit");
        synchronized (this) {
            if (raw == chartRaw && state == chartState) state = NONE; else { chartRaw = raw; chartState = state; }
        }
        if (v >= 0f) chart.average(v, System.currentTimeMillis());
        if (detail && state != NONE) log(new StringBuffer(48).append("raw ").append(raw).append(" unit ").append(unit).append(" state ").append(state).toString());
    }

    /* Metres; 0 counts only once another height has come, before that it can mean "not known". */
    private void height(int h) {
        synchronized (this) {
            if (h != NONE && h != 0) heightSeen = true;
            if (h < -450 || h > 9000 || !heightSeen) {
                altitude = NONE;
                return;
            }
            if (altitude == NONE || Math.abs(h - altitude) >= ALT_HOLD) {
                altitude = Math.round(h / (float) ALT_STEP) * ALT_STEP;
            }
            if (heights) return;
            heights = true;
        }
        log(SpeedBadge.cat("the first altitude: ", new Integer(h)));
    }

    // ------------------------------------------------------------ for the player

    /* The bar's value: the one asked for, once the car really sends it. */
    private int pick(boolean own) {
        if ("auto".equals(want)) return !nowKnown ? 0 : (own ? sentHour : chart.standing()) ? HOUR : !own && chart.estimated() ? ABOUT : NOW;
        if ("boost".equals(want)) {
            if (moved[BOOST]) return BOOST;
            if (moved[BOOST_PERCENT]) return BOOST_PERCENT;
        }
        if ("power".equals(want) && moved[POWER]) return POWER;
        if ("torque".equals(want) && moved[TORQUE]) return TORQUE;
        return 0;
    }

    private float full(int k) {
        float f = k == BOOST ? (max[k] > 0f && absLow >= 0.5f ? max[k] - 1f : max[k]) : max[k];
        if (k == BOOST && f < 1f) f = 1.6f;
        if (k == BOOST_PERCENT) f = 100f;
        if (k == POWER && f <= 0f) f = 200f;
        if (k == TORQUE && f <= 0f) f = 600f;
        return Math.max(f, high[k]);
    }

    /* The end of the bar for the consumption right now: the highest of the last 2 minutes,
       within its limits. A kick shorter than HELD_MS only fills the bar, and so does creeping along. */
    private int end(int used, long now) {
        long part = now / PART_MS, second = now / 1000L;
        int l = (int) (second % least.length);
        if (leastAt[l] != second) least[l] = Integer.MAX_VALUE;
        leastAt[l] = second;
        least[l] = Math.min(least[l], used);
        int held = Integer.MAX_VALUE;
        for (int j = 0; j < least.length; j++) held = Math.min(held, second - leastAt[j] < least.length ? least[j] : 0);
        int i = (int) (part % top.length), most = NOW_FULL;
        if (topAt[i] != part) top[i] = 0;
        topAt[i] = part;
        top[i] = Math.max(top[i], held);
        for (int j = 0; j < top.length; j++) {
            if (topAt[j] <= part && part - topAt[j] < top.length) most = Math.max(most, top[j]);
        }
        return endNow = Math.min(most, NOW_MOST);
    }

    /* The line without its numbers at both ends. */
    synchronized String line(long now) {
        boolean own = own(now);
        int used = own ? sentNow : chart.tenths(now);
        nowKnown = used != NONE || (own || !chart.strange()) && (nowKnown || !own && chart.sent());
        /* The car's own average since the start, or until it gives one the bars' of this start,
           in the car's unit; before that is known a car in mph has mpg. */
        int fuel = consumption, unit = consumptionUnit == NONE && mph ? MPG_US : consumptionUnit;
        if (fuel == NONE) {
            fuel = chart.trip(now);
            if (fuel != NONE && far(unit) > 0f) fuel = fuel == 0 ? 990 : Math.min(990, Math.round(far(unit) * 100f / fuel));
            else if (fuel != NONE) unit = LP100KM;
        }
        int k = pick(own);
        if (k != kind) {
            if (k < NOW || kind < NOW) log(SpeedBadge.cat("bar: ", KINDS[k]));
            kind = k;
        }
        int scale = k == BOOST ? 100 : 1;
        return new StringBuffer(64).append(k).append(' ')
                .append(k == 0 ? NONE : k >= NOW ? used : Math.round(value[k] * scale)).append(' ')
                .append(k == 0 ? NONE : k >= NOW ? end(k != HOUR && (own || chart.rolling()) ? used : 0, now) : Math.round(full(k) * scale)).append(' ')
                .append(fuel).append(' ').append(unit).append(' ').append(altitude).toString();
    }

    /* What the chart gave and what was made of it, to check the sum after a drive. */
    private void logNow(long now) {
        if (!detail || own(now) || !nowKnown || now - nowLogAt < NOW_LOG_MS && now >= nowLogAt) return;
        nowLogAt = now;
        int t = chart.tenths(now);
        log(new StringBuffer(64).append("chart ").append(chart.in(now)).append(" -> ")
                .append(t == NONE ? "-" : String.valueOf(t / 10f)).append(chart.standing() ? " l/h" : "").append(t == NONE ? "" : chart.estimated() ? " estimated" : chart.guessed() ? " guessed" : "").append(" of ").append(endNow / 10).toString());
    }

    private void write(long now) throws Exception {
        String line = line(now);
        logNow(now);
        if (line.equals(written) && now - writtenAt < BEAT_MS && now >= writtenAt) {
            return;
        }
        seq = seq >= 9999 ? 1 : seq + 1;
        FileOutputStream out = new FileOutputStream(STATE);
        try {
            out.write(new StringBuffer(80).append(seq).append(' ').append(line).append(' ').append(seq).append('\n')
                    .toString().getBytes());
        } finally {
            out.close();
        }
        written = line;
        writtenAt = now;
    }

    static void log(String what) {
        synchronized (FILE) {
            FileOutputStream out = null;
            try {
                if (new File(LOG).length() >= LOG_MAX) {
                    return;
                }
                out = new FileOutputStream(LOG, true);
                out.write(new StringBuffer(what.length() + 14).append(t0 == 0 ? 0 : System.currentTimeMillis() - t0)
                        .append(' ').append(what).append('\n').toString().getBytes());
            } catch (Throwable ignored) {
            } finally {
                try {
                    if (out != null) out.close();
                } catch (Throwable ignored) {
                }
            }
        }
    }
}
