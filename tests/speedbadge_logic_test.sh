#!/bin/bash
# The speed badge's limit logic (ClusterMapSpeed.jar's SpeedBadge) against
# stand-ins of the stock DSI classes, loaded by a different class loader from
# the jar, as on the unit:
#  - the navigation's sign types as speed limits (the stock table);
#  - the navigation's current sign: its limit field first, else the sign
#    types from the one the sign puts first, an end sign as no limit,
#    nothing from an update that is not valid or a recommended speed;
#  - km/h and mph between the sign's unit and the badge's;
#  - the camera's sign before the navigation's;
#  - all three navigation attributes let go when the badge goes off;
#  - the car's clock for the route tile (CarClock): written only while it
#    listens, let go and its file removed when the tile goes off;
#  - the car data (CarData): the boost's unit, the bar's source and end, mpg and
#    gallons an hour, a chart that does not fade, values that are not valid,
#    its file, let go when it goes off.
#
#   tests/speedbadge_logic_test.sh [ClusterMapSpeed.jar]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
JAR=${1:-"$ROOT/build/ClusterMapSpeed.jar"}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/fakes"
# The build's stand-ins, with the test's own in place of the ones it fills in.
SRCS=()
while IFS= read -r f; do
    rel=${f#"$ROOT/java/speedbadge/stubs/"}
    [ -f "$ROOT/tests/speedbadge_fakes/$rel" ] || SRCS+=("$f")
done < <(find "$ROOT/java/speedbadge/stubs" -name '*.java')
while IFS= read -r f; do SRCS+=("$f"); done < <(find "$ROOT/tests/speedbadge_fakes" -name '*.java')
javac --release 8 -nowarn -d "$T/fakes" "${SRCS[@]}"
cat > "$T/Run.java" <<'JAVA'
import java.lang.reflect.*;
import java.net.*;

public class Run {
    /* The clock as the car sends it (ClockTime), and the listener's call. */
    public static class Clock {
        public int hours = 18, minutes = 26, seconds = 5;
        public float timeZone = 2f;
        public boolean summerTime = false;
    }

    public interface ClockListener {
        void updateClockTime(Clock c, int valid);
    }

    /* The car data as the car sends it. */
    public static class High { public float absChargingAirPressure, currentOutputPower; public byte relChargingAirPressure = -1; public int currentTorque, engineSpeed = 1500; public Speed vehicleSpeed; }
    public static class Speed { public int speedValueState = 1; public float speedValue; public int speedUnit; }
    public static class Maxima { public float maxChargingAirPressure; public int maxOutputPower, maxTorque; }
    public static class Fuel { public int state = 1, consumptionUnit; public float consumptionValue; }
    public static class Count { public int state = 1, value; }
    public static class Bar { public Fuel averageConsumption = new Fuel(); public Count valueCounter = new Count(); }
    public static class Place { public int height; }

    public interface CarListener {
        void updateDynamicVehicleInfoHighFrequent(High d, int valid);
        void updateSemiStaticVehicleData(Maxima d, int valid);
        void updateBCShortTermAverageConsumption1(Fuel d, int valid);
        void updateBCLongTermAverageConsumption1(Fuel d, int valid);
        void updateBCCurrentConsumption1(Fuel d, int valid);
        void updateBCStatisticsTimeCurrentPeriodAC1(Fuel d, int valid);
        void updateBCStatisticsTimeAC1(Bar d, int valid);
        void updateSoPosPosition(Place d, int valid);
    }

    static Object carData(Class<?> c, String bar) throws Exception {
        Constructor<?> n = c.getDeclaredConstructor();
        n.setAccessible(true);
        Object o = n.newInstance();
        set(o, "want", bar);
        return o;
    }

    static void send(Object car, String what, Object value, int valid) throws Throwable {
        for (Method m : CarListener.class.getMethods()) {
            if (m.getName().equals(what)) ((InvocationHandler) car).invoke(null, m, new Object[] {value, valid});
        }
    }

    static int engine = 1500;

    static void boost(Object car, float pressure, float power, int torque) throws Throwable {
        High h = new High();
        h.engineSpeed = engine;
        h.absChargingAirPressure = pressure;
        h.currentOutputPower = power;
        h.currentTorque = torque;
        send(car, "updateDynamicVehicleInfoHighFrequent", h, 1);
    }

    static Object line(Object car) throws Exception {
        Method m = car.getClass().getDeclaredMethod("line", long.class);
        m.setAccessible(true);
        return m.invoke(car, System.currentTimeMillis());
    }

    static int fails;
    static ClassLoader stock;

    static void check(String what, Object got, Object want) {
        if (String.valueOf(got).equals(String.valueOf(want))) {
            System.out.println("ok    " + what);
        } else {
            System.out.println("FAIL  " + what + ": got " + got + ", want " + want);
            fails++;
        }
    }

    /* Half an hour of town and motorway as the car would send it: the average of
       the running five minutes with two decimals, idling at red lights included,
       and the speed, each once a second and not at the same moment, the speed
       4 % too high. */
    /* The chart's value v, sent for a while at the end of a bar 5 km long that has used just that all along. */
    static void chartNow(Object data, Fuel fuel, High rolling, float v) throws Throwable {
        fuel.consumptionValue = v;
        send(data, "updateDynamicVehicleInfoHighFrequent", rolling, 1);
        send(data, "updateBCStatisticsTimeCurrentPeriodAC1", fuel, 1);
        Object f = get(data, "chart");
        float a = (Float) get(f, "value");
        long now = System.currentTimeMillis();
        set(f, "kind", 1);
        set(f, "before", a);
        set(f, "barAt", now - 290000);
        set(f, "dist", 5.0);
        double[] used = (double[]) get(f, "used"), km = (double[]) get(f, "km");
        long[] at = (long[]) get(f, "at");
        for (int i = 0; i < 12; i++) {
            at[i] = now - (12 - i) * 500;
            km[i] = 5 - (12 - i) * 0.007;
            used[i] = a * km[i] / 100;
        }
        set(f, "n", 12);
        set(f, "from", 0);
    }
    /* Whether a finished bar starts a new one: the first or the second after subscribing. */
    static int bars(Class<?> cd, Object done, int more) throws Throwable {
        Object data = carData(cd, "auto");
        set(data, "askedAt", System.currentTimeMillis());
        for (int i = 0; i <= more; i++) send(data, "updateBCStatisticsTimeAC1", done, 1);
        return (Integer) get(get(data, "chart"), "kind");
    }
    /* Town, a red light with start-stop: engine on 5 s, off 20 s, on again 5 s; and a bar that begins while it is off. */
    static void stopStart(Class<?> c) throws Exception {
        for (int late = 0; late < 2; late++) {
            Constructor<?> make = c.getDeclaredConstructor();
            make.setAccessible(true);
            Object f = make.newInstance();
            Method speed = c.getDeclaredMethod("speed", float.class, long.class), bar = c.getDeclaredMethod("bar", float.class, long.class),
                    average = c.getDeclaredMethod("average", float.class, long.class), tenths = c.getDeclaredMethod("tenths", long.class);
            for (Method m : new Method[] {speed, bar, average, tenths}) m.setAccessible(true);
            double km = 0, litres = 0, before = 8;
            int start = late == 0 ? 1000 : 2800;            // the light, tenths of a second into the bar
            StringBuffer said = new StringBuffer();
            for (int i = 0; i < start + 350; i++) {
                long t = 9000000L + i * 100L;
                if (i % 3000 == 0) {
                    if (i > 0) before = Math.round(litres / km * 10000) / 100.0;
                    bar.invoke(f, (float) before, t);
                    km = litres = 0;
                }
                int stop = i - start;
                double v = stop < 0 ? 50 : 0, hour = stop < 0 ? 4 : stop >= 50 && stop < 250 ? 0 : 1.2;
                km += v / 36000;
                litres += hour / 36000;
                double part = (i % 3000 + 5) / 3000.0, a = km > 0 ? Math.min(655.34, litres / km * 100) : litres > 0 ? 655.34 : 0;
                if (i % 10 == 0) speed.invoke(f, (float) v, t);
                if (i % 5 == 0) average.invoke(f, (float) (Math.round((before + (a - before) * part * part) * 100) / 100.0), t);
                int got = (Integer) tenths.invoke(f, t);
                if (stop == 40 || stop == 240 || stop == 340) said.append(got >= 9 && got <= 16 ? "idle " : got >= 0 && got <= 2 ? "off " : got + " ");
            }
            check(late == 0 ? "start-stop at a red light" : "and a new bar while the engine is off", said.toString().trim(), "idle off idle");
        }
    }
    /* Rolling to a light without fuel, idling again below 15 km/h, 8 s standing, moving off to 50: no 99.9,
       no bumps at speed from the steps of the car's value, and the right number again soon after. */
    static void rollAndGo(Class<?> c) throws Exception {
        for (int at = 400; at <= 2300; at += 950) {        // where in the bar, tenths of a second
            Constructor<?> make = c.getDeclaredConstructor();
            make.setAccessible(true);
            Object f = make.newInstance();
            Method speed = c.getDeclaredMethod("speed", float.class, long.class), bar = c.getDeclaredMethod("bar", float.class, long.class),
                    average = c.getDeclaredMethod("average", float.class, long.class), tenths = c.getDeclaredMethod("tenths", long.class);
            for (Method m : new Method[] {speed, bar, average, tenths}) m.setAccessible(true);
            double km = 0, litres = 0, v = 60;
            int rolling = 0, idling = 0, low = 0, off = 0, after = 0;
            bar.invoke(f, 9f, 9000000L);
            for (int i = 0; i < at + 700; i++) {
                long t = 9000000L + i * 100L;
                int s = i - at;                             // 0: foot off, 60 km/h, 3 km/h less a second
                if (s >= 0 && s < 280) v = Math.max(0, v - 0.3);
                boolean go = s >= 280 && v < 50;
                if (go) v += 0.6;
                double hour = s < 0 ? 4.5 : s < 280 ? v > 15 ? 0 : 1.2 : go ? 3 + v * 0.35 : 4;
                km += v / 36000;
                litres += hour / 36000;
                double part = (i + 5) / 3000.0, a = litres / km * 100;
                if (i % 10 == 0) speed.invoke(f, (float) Math.round(v), t);
                if (i % 5 == 0) average.invoke(f, (float) (Math.round((9 + (a - 9) * part * part) * 100) / 100.0), t);
                int got = (Integer) tenths.invoke(f, t);
                if (s >= 40 && s < 150) rolling = Math.max(rolling, got);
                if (s >= 150 && s < 185) low = Math.max(low, got);
                if (s == 190) idling = got;                 // 3 km/h: idling shows, but in a bar's first minute a step is too much fuel
                if (go && v >= 4) off = Math.max(off, got);
                if (s == 600) after = got;
            }
            String said = "at " + at / 10 + " s: rolling at most " + rolling + ", below 15 km/h " + low + ", at the end " + idling + ", moving off " + off + ", then " + after;
            check(said, rolling <= 15 && low <= 150 && (idling >= 60 || at < 600) && off >= 200 && off <= 650 && Math.abs(after - 80) <= 20, true);
        }
    }
    static void drive(Class<?> c, String what) throws Exception {
        Constructor<?> make = c.getDeclaredConstructor();
        make.setAccessible(true);
        Object f = make.newInstance();
        Method speed = c.getDeclaredMethod("speed", float.class, long.class), bar = c.getDeclaredMethod("bar", float.class, long.class),
                average = c.getDeclaredMethod("average", float.class, long.class), tenths = c.getDeclaredMethod("tenths", long.class),
                trip = c.getDeclaredMethod("trip", long.class);
        Method estimated = c.getDeclaredMethod("estimated");
        int about = 0;
        for (Method m : new Method[] {speed, bar, average, tenths, trip, estimated}) m.setAccessible(true);
        java.util.Random dice = new java.util.Random(1);
        double km = 0, litres = 0, all = 0, v = 0, use = 8, off = 0, worst = 0;
        int seen = 0, blank = 0, bad = 0, stood = 0, idle = 0, early = 0, still = 0, far = 0;
        double before = 24;                                 // the finished bar's average
        double[] kms = new double[18001], used = new double[18001];
        for (int i = 1; i <= 18000; i++) {                  // tenths of a second
            long t = 5000000L + i * 100L;
            if (i % 3000 == 1) {
                if (i > 1) {
                    before = Math.round(litres / km * 10000) / 100.0;
                    bar.invoke(f, (float) before, t);
                }
                km = litres = 0;
            }
            if (i % 150 == 1) {                             // another pedal every 15 s
                off = (i / 150) % 12 == 11 ? 0 : i < 9000 ? 25 + dice.nextInt(35) : 90 + dice.nextInt(45);
                use = off == 0 ? 0 : 1 + dice.nextInt(i < 9000 ? 18 : 12);
            }
            v += Math.max(-1.0, Math.min(0.6, off - v));
            double step = v / 36000;
            km += step;
            double burnt = step * use / 100 + (v < 4 ? 1.0 / 36000 : 0);   // a litre an hour while standing
            litres += burnt;
            all += burnt;
            kms[i] = kms[i - 1] + step;
            used[i] = used[i - 1] + step * use;
            if (i % 10 == 3) speed.invoke(f, (float) (v * 1.04), t);
            double a = km > 0 ? litres / km * 100 : 0;
            /* the car fades the new bar in over the finished one */
            int in = (i - 1) % 3000;
            double part = Math.min(1, (in + 5) / 3000.0), from = Math.min(before, 20);
            double sent = from + (Math.min(a, 655.34) - from) * part * part;      // it never starts above 20
            if (i % 5 == 2 + dice.nextInt(2) && a > 0) average.invoke(f, Math.round(sent * 100) / 100f, t);
            int got = (Integer) tenths.invoke(f, t);
            if (i <= 3000 && got != -99999) {               // nothing measured yet: only rolling, and said to be so
                if ((Boolean) estimated.invoke(f)) about++;
                else early++;
            }
            if (i > 3600 && (Boolean) estimated.invoke(f)) early++;
            if (i > 3600 && got == -99999) blank++;         // from then on there is always a number
            if (i <= 3000 || in < 450) continue;            // the first bar's age is not known; 25 s and the first metres
            still = v < 1 ? still + 1 : 0;
            if (still > 12 && got != -99999) {              // the speed comes once a second
                stood++;
                if (got >= 3 && got <= 20) idle++;          // litres an hour
            }
            if (v < 20) continue;
            if (got == -99999) continue;
            /* right if it was so at some moment of the last seconds */
            double low = 99, high = 0;
            for (int w = 10; w <= 50; w += 5) for (int late = 0; late <= 15; late += 5) {
                double d = kms[i - late] - kms[i - late - w];
                double u = (used[i - late] - used[i - late - w]) / d;
                low = Math.min(low, u);
                high = Math.max(high, u);
            }
            seen++;
            double miss = Math.max(low - got / 10.0, got / 10.0 - high);
            if (miss > 1.5) bad++;
            if (miss > 4) far++;
            worst = Math.max(worst, miss);
        }
        System.out.println("      " + what + ": " + seen + " readings, " + bad + " off by more than 1.5, " + far + " by more than 4, worst "
                + Math.round(worst * 10) / 10.0 + ", " + blank + " blank; standing " + stood + ", right " + idle);
        double whole = all / kms[18000] * 100, own = (Integer) trip.invoke(f, 5000000L + 1800000L) / 10.0;
        System.out.println("      " + what + ": all of it " + own + ", really " + Math.round(whole * 100) / 100.0);
        check("a drive, " + what + ": its own average", Math.abs(own - whole) < 0.2, true);
        check("a drive, " + what + ": right to 1.5 l/100 km in 85 of 100, to 4 in 95", seen > 8000 && bad < seen * 15 / 100 && far < seen * 5 / 100, true);
        check("a drive, " + what + ": before it can be known an estimate, and after it none", early == 0 && about > 2000, true);
        check("a drive, " + what + ": a litre an hour while standing", stood > 100 && idle > stood * 8 / 10, true);
        check("a drive, " + what + ": always a number once a bar has begun", blank, 0);
    }

    /* The unit starts on the way: an estimate, without a leap from the first speed (0), none
       standing, and none for good from a car whose chart never begins a bar. */
    static void cold(Class<?> fn) throws Exception {
        Constructor<?> make = fn.getDeclaredConstructor();
        make.setAccessible(true);
        Object f = make.newInstance();
        Method speed = fn.getDeclaredMethod("speed", float.class, long.class), value = fn.getDeclaredMethod("average", float.class, long.class);
        Method tenths = fn.getDeclaredMethod("tenths", long.class), estimated = fn.getDeclaredMethod("estimated");
        for (Method m : new Method[] {speed, value, tenths, estimated}) m.setAccessible(true);
        speed.invoke(f, 0f, 4999000L);
        speed.invoke(f, 54f, 5000000L);
        check("the unit starts on the way, no chart yet: nothing", tenths.invoke(f, 5000000L), -99999);
        int most = 0, none = 0, stood = 0, late = 0;
        for (int i = 0; i < 4500; i++) {
            long now = 5000000L + i * 100L;
            float v = i >= 600 && i < 800 ? 0f : 54f;
            if (i % 10 == 0) speed.invoke(f, v, now);
            if (i % 5 == 0) value.invoke(f, 20f - i / 1000f, now);
            int got = (Integer) tenths.invoke(f, now);
            if (i < 600) {
                most = Math.max(most, got);
                if (got == -99999 || !(Boolean) estimated.invoke(f)) none++;
            }
            if (i >= 610 && i < 800 && got != -99999) stood++;
            if (i > 3500 && got != -99999) late++;
        }
        check("the unit starts on the way: an estimate at once, steady speed as such", none == 0 && most > 30 && most < 100, true);
        check("none standing", stood, 0);
        check("no bar ever: not for good", late, 0);
    }

    static void missedAll(Class<?> fn) throws Exception {
        int found = 0, seen = 0, off = 0, far = 0;
        for (int at = 100; at <= 1500; at += 200) {
            int[] of = missed(fn, at, true);
            if (of[0] > 300) found++;
            seen += of[0];
            off += of[1];
            far += of[2];
        }
        check("a missed bar begin is found out in " + found + " of 8 starts, at least half", found >= 4, true);
        check("then right to 1.5 l/100 km in 85 of 100, to 4 in 95: of " + seen + " " + off + " and " + far + " are off",
                off < seen * 15 / 100 && far < seen * 5 / 100, true);
    }

    /* The unit starts in the middle of a bar, which the car says only at the next one: it is found out
       from the values (MissedBar), not always, but then mostly right; not from a chart that does not fade.
       Readings while it was found: all, off by more than 1.5, by more than 4 l/100 km. */
    static int[] missed(Class<?> fn, int start, boolean fades) throws Exception {
        Constructor<?> make = fn.getDeclaredConstructor();
        make.setAccessible(true);
        Object f = make.newInstance();
        Method speed = fn.getDeclaredMethod("speed", float.class, long.class), value = fn.getDeclaredMethod("average", float.class, long.class);
        Method bar = fn.getDeclaredMethod("bar", float.class, long.class), last = fn.getDeclaredMethod("last", float.class);
        Method tenths = fn.getDeclaredMethod("tenths", long.class), guessed = fn.getDeclaredMethod("guessed"), trip = fn.getDeclaredMethod("trip", long.class);
        for (Method m : new Method[] {speed, value, bar, last, tenths, guessed, trip}) m.setAccessible(true);
        double km = 0, l = 0, v = 0, was = 0, from = 9, seenKm = 0, seenL = 0;
        double[] lit = new double[6001], way = new double[6001];
        int first = 0, seen = 0, off = 0, far = 0;
        last.invoke(f, (float) from);
        for (int i = 1; i <= 6000; i++) {                   // tenths of a second, two bars
            long now = 5000000L + i * 100L;
            if (i == 3001) {
                from = l / km * 100;
                bar.invoke(f, (float) from, now);
                km = l = 0;
            }
            double want = i % 700 < 90 ? 0 : 40 + 25 * ((i / 700) % 3);
            was = v;
            v += Math.max(-0.7, Math.min(0.45, want - v));
            double gain = (v - was) * 10, hour = v < 3 ? 1.2 : gain < -2 ? 0 : 1.2 + 0.04 * v + 0.035 * v * Math.max(gain, -1);
            hour = Math.max(0, hour);
            km += v / 36000;
            l += hour / 36000;
            way[i] = way[i - 1] + v / 36000;
            lit[i] = lit[i - 1] + hour / 36000;
            double part = fades ? Math.min(1, ((i - 1) % 3000 + 5) / 3000.0) : 1, a = km > 0 ? Math.min(655.34, l / km * 100) : 655.34;
            if (i < start) continue;
            seenKm += v / 36000;
            seenL += hour / 36000;
            if (i % 10 == 0) speed.invoke(f, (float) v, now);
            if (i % 5 == 0) value.invoke(f, (float) (Math.round((from + (a - from) * part * part) * 100) / 100.0), now);
            int got = (Integer) tenths.invoke(f, now);
            if (i > 3000 || got == -99999 || (Boolean) guessed.invoke(f)) continue;
            if (first == 0) first = i - start;
            if (v < 30) continue;
            double low = 99, high = 0;
            for (int w = 10; w <= 50; w += 5) for (int late = 0; late <= 15 && i - late - w > 0; late += 5) {
                double u = (lit[i - late] - lit[i - late - w]) / (way[i - late] - way[i - late - w]) * 100;
                low = Math.min(low, u);
                high = Math.max(high, u);
            }
            seen++;
            double miss = Math.max(low - got / 10.0, got / 10.0 - high);
            if (miss > 1.5) off++;
            if (miss > 4) far++;
        }
        String said = (fades ? "a missed bar begin, " + start / 10 + " s late: found after " : "a chart that does not fade, found after ") + first / 10 + " s, " + off + " of " + seen + " off by more than 1.5, " + far + " by more than 4";
        if (fades) System.out.println("      " + said);
        else check(said, first == 0, true);
        double own = (Integer) trip.invoke(f, 5600000L) / 10.0;
        if (fades) check("and the average of what was seen " + own, Math.abs(own - seenL / seenKm * 100) < 1.2, true);
        return new int[] {seen, off, far};
    }

    /* A chart that does not fade: nothing instead of a wrong number, the average still right;
       and one that fades again after it is believed again. */
    static void strange(Class<?> fn) throws Exception {
        Constructor<?> make = fn.getDeclaredConstructor();
        make.setAccessible(true);
        Object f = make.newInstance();
        Method speed = fn.getDeclaredMethod("speed", float.class, long.class), value = fn.getDeclaredMethod("average", float.class, long.class);
        Method bar = fn.getDeclaredMethod("bar", float.class, long.class), tenths = fn.getDeclaredMethod("tenths", long.class);
        Method trip = fn.getDeclaredMethod("trip", long.class);
        for (Method m : new Method[] {speed, value, bar, tenths, trip}) m.setAccessible(true);
        double km = 0, l = 0, p = 8, allKm = 0, allL = 0;
        int shown = 0, seen = 0, back = 0, own = 0;
        for (int i = 0; i < 21000; i++) {                   // tenths of a second; from the fifth bar on it fades
            long now = 5000000L + i * 100L;
            double v = i % 1200 < 150 ? 0 : 60, hour = v == 0 ? 1 : i % 400 < 200 ? 6 : 2, s = i % 3000 / 3000.0;
            km += v / 36000;
            l += hour / 36000;
            allKm += v / 36000;
            allL += hour / 36000;
            double a = km > 0.00001 ? Math.min(655, l / km * 100) : 0;
            if (i % 3000 == 0 && i > 0) {
                bar.invoke(f, (float) a, now);
                p = Math.min(20, a);
                km = l = 0;
                a = 0;
            }
            if (i % 10 == 0) speed.invoke(f, (float) v, now);
            if (i % 5 == 0) value.invoke(f, (float) (Math.round((i < 12000 ? a : p + (a - p) * s * s) * 100) / 100.0), now);
            int got = (Integer) tenths.invoke(f, now);
            if (i > 3000 && i < 12000) {
                seen++;
                if (got != -99999) shown++;
            }
            if (i == 11999) own = (Integer) trip.invoke(f, now);
            if (i == 11999) check("another chart: its average", Math.abs(own - allL / allKm * 1000) < 5, true);
            if (i > 16500 && got != -99999) back++;
        }
        check("a chart that does not fade: nothing shown in 95 of 100", shown < seen / 20, true);
        check("one that fades after it: shown again", back > 4300, true);
    }

    static Object get(Object o, String name) throws Exception {
        Field f = o.getClass().getDeclaredField(name);
        f.setAccessible(true);
        return f.get(o);
    }

    static void set(Object o, String name, Object v) throws Exception {
        Field f = o.getClass().getDeclaredField(name);
        f.setAccessible(true);
        f.set(o, v);
    }

    /* A current sign as the navigation sends it. */
    static Object sign(int prio, int one, int two, int three, Object limit) throws Exception {
        Class<?> c = stock.loadClass("org.dsi.ifc.trafficregulation.TrafficSignInformation");
        Object s = c.getDeclaredConstructor().newInstance();
        c.getField("highestPrioritySign").setInt(s, prio);
        c.getField("trafficSignOne").setInt(s, one);
        c.getField("trafficSignTwo").setInt(s, two);
        c.getField("trafficSignThree").setInt(s, three);
        c.getField("highestPrioritySpeedLimit").set(s, limit);
        return s;
    }

    static Object info(int limit, int type, int unit) throws Exception {
        return stock.loadClass("org.dsi.ifc.trafficregulation.SpeedLimitInfo")
                .getConstructor(int.class, int.class, int.class).newInstance(limit, type, unit);
    }

    public static void main(String[] a) throws Throwable {
        System.setProperty("clustermap.speedbadge.log", a[2]);
        stock = new URLClassLoader(new URL[] {new java.io.File(a[0]).toURI().toURL()}, ClassLoader.getPlatformClassLoader());
        URLClassLoader jar = new URLClassLoader(new URL[] {new java.io.File(a[1]).toURI().toURL()}, stock) {
            protected Class<?> loadClass(String n, boolean r) throws ClassNotFoundException {
                synchronized (getClassLoadingLock(n)) {
                    Class<?> c = findLoadedClass(n);
                    if (c == null && n.startsWith("local.")) c = findClass(n);
                    return c != null ? c : super.loadClass(n, r);
                }
            }
        };
        Class<?> sb = jar.loadClass("local.clustermap.SpeedBadge");
        if (sb.getClassLoader() != jar) throw new IllegalStateException("SpeedBadge not from the jar loader");

        // The stock table of sign types (DSITrafficRegulation).
        Method signLimit = sb.getDeclaredMethod("signLimit", int.class);
        signLimit.setAccessible(true);
        int[][] table = {
            {2, 5}, {11, 50}, {13, 60}, {15, 70}, {17, 80}, {27, 160}, {28, 200},
            {30, 5}, {39, 50}, {55, 160}, {122, 250}, {125, 200},
            {60, -1}, {114, -1}, {119, -1}, {121, -1}, {123, -1}, {124, -1},
            {0, 0}, {1, 0}, {29, 0}, {56, 0}, {115, 0}, {126, 0},
        };
        for (int[] t : table) check("sign type " + t[0], signLimit.invoke(null, t[0]), t[1]);

        Constructor<?> ctor = sb.getDeclaredConstructor();
        ctor.setAccessible(true);
        Object badge = ctor.newInstance();
        Class<?> tsi = stock.loadClass("org.dsi.ifc.trafficregulation.TrafficSignInformation");
        Method update = sb.getMethod("updateCurrentTrafficSign", tsi, int.class);
        String[][] cases = {
            // what, then the expected limit and unit (0 km/h, 1 mph)
            {"limit field 70 km/h (as an A6 C7.5 sends it)", "70", "0"},
            {"limit field -1: the sign type puts 70", "70", "0"},
            {"second sign first: 60 before 50", "60", "0"},
            {"an end-of-limit sign: no limit", "0", "0"},
            {"an update that is not valid: no limit", "0", "0"},
            {"a recommended speed is no limit", "0", "0"},
            {"limit field 30 mph", "30", "1"},
            {"the start-up empty sign (prio 1, no types, -1 mph)", "0", "0"},
        };
        Object[][] in = {
            {sign(1, 15, 0, 0, info(70, 1, 0)), 1},
            {sign(1, 15, 0, 0, info(-1, 1, 1)), 1},
            {sign(2, 11, 13, 0, null), 1},
            {sign(1, 60, 0, 0, null), 1},
            {sign(1, 15, 0, 0, info(70, 1, 0)), 2},
            {sign(1, 0, 0, 0, info(90, 2, 0)), 1},
            {sign(1, 0, 0, 0, info(30, 1, 1)), 1},
            {sign(1, 0, 0, 0, info(-1, 1, 1)), 1},
        };
        for (int i = 0; i < cases.length; i++) {
            update.invoke(badge, in[i][0], in[i][1]);
            check(cases[i][0], get(badge, "signLimit") + " " + get(badge, "signUnit"), cases[i][1] + " " + cases[i][2]);
        }
        update.invoke(badge, sign(1, 15, 0, 0, info(70, 1, 0)), 1);
        String log = new String(java.nio.file.Files.readAllBytes(new java.io.File(a[2]).toPath()));
        check("the log says where a limit came from", log.contains("navigation sign: 70 km/h, from limit field"), true);
        check("the log has the sign's content", log.contains("navigation sign content: prio 1, signs 15 0 0"), true);

        // Units: the badge's (1 km/h, 2 mph) against the sign's (0 km/h, 1 mph).
        Method inUnit = sb.getDeclaredMethod("inUnit", int.class, int.class);
        inUnit.setAccessible(true);
        check("30 mph on a km/h badge", inUnit.invoke(badge, 30, 1), 48);
        check("50 km/h on a km/h badge", inUnit.invoke(badge, 50, 0), 50);
        check("no limit stays none", inUnit.invoke(badge, -1, 0), 0);
        set(badge, "unit", 2);
        check("50 km/h on an mph badge", inUnit.invoke(badge, 50, 0), 31);
        check("30 mph on an mph badge", inUnit.invoke(badge, 30, 1), 30);
        set(badge, "unit", 1);

        // The badge's limit: the camera's sign first, the navigation's second.
        Method limit = sb.getDeclaredMethod("limit");
        limit.setAccessible(true);
        update.invoke(badge, sign(1, 11, 0, 0, info(50, 1, 0)), 1);
        check("navigation only: 50", limit.invoke(badge), 50);
        Object tsd = get(badge, "tsd");
        ((int[]) get(tsd, "type"))[0] = 1;
        ((int[]) get(tsd, "value"))[0] = 80;
        ((String[]) get(tsd, "from"))[0] = "fusion";
        check("camera 80 and navigation 50: the camera's", limit.invoke(badge), 80);
        ((int[]) get(tsd, "type"))[0] = 0;
        check("camera gone: the navigation's again", limit.invoke(badge), 50);

        // Off: every attribute subscribed is let go, not only the current sign.
        Object dsi = stock.loadClass("org.dsi.ifc.base.DSIBase").getDeclaredConstructor().newInstance();
        set(badge, "signDsi", dsi);
        Method unsubscribe = sb.getDeclaredMethod("unsubscribe");
        unsubscribe.setAccessible(true);
        unsubscribe.invoke(badge);
        check("off lets go of 2, 3 and 4", get(dsi, "calls").toString().trim(), "clear 2 clear 3 clear 4");
        check("off forgets the limit", get(badge, "signLimit"), 0);

        // The route tile's car clock: nothing written while the tile is off.
        java.io.File clock = new java.io.File(a[2] + ".clock");
        System.setProperty("clustermap.carclock.state", clock.getPath());
        System.setProperty("clustermap.carclock.log", a[2] + ".clocklog");
        Class<?> cc = jar.loadClass("local.clustermap.CarClock");
        Constructor<?> ccNew = cc.getDeclaredConstructor();
        ccNew.setAccessible(true);
        InvocationHandler car = (InvocationHandler) ccNew.newInstance();
        Method tick = ClockListener.class.getMethod("updateClockTime", Clock.class, int.class);
        Object[] now = {new Clock(), 1};
        car.invoke(null, tick, now);
        check("tile off: the clock is not written", clock.exists(), false);
        Object clockDsi = stock.loadClass("org.dsi.ifc.base.DSIBase").getDeclaredConstructor().newInstance();
        set(car, "dsi", clockDsi);
        car.invoke(null, tick, now);
        check("tile on: the clock is written", clock.exists()
                && new String(java.nio.file.Files.readAllBytes(clock.toPath())).startsWith("18 26 5 2.0 0 "), true);
        Method off = cc.getDeclaredMethod("unsubscribe");
        off.setAccessible(true);
        off.invoke(null);
        check("tile off again: the clock's calls let go", get(clockDsi, "calls").toString().trim(), "clear 3 clear 7");
        check("tile off again: its file is gone", clock.exists(), false);
        car.invoke(null, tick, now);
        check("tile off again: a late update writes nothing", clock.exists(), false);

        // The car data (CarData): kind value full consumption unit altitude.
        java.io.File carState = new java.io.File(a[2] + ".cardata");
        System.setProperty("clustermap.cardata.state", carState.getPath());
        System.setProperty("clustermap.cardata.log", a[2] + ".cardatalog");
        Class<?> cd = jar.loadClass("local.clustermap.CarData");
        String none = "0 -99999 -99999", rest = " -99999 -99999 -99999";
        Object data = carData(cd, "boost");
        check("car data: nothing sent", line(data), none + rest);
        boost(data, 0f, 0f, 0);
        check("car data: fields that never change are not values", line(data), none + rest);
        data = carData(cd, "boost");
        boost(data, 1.0f, 20f, 100);
        boost(data, 2.2f, 90f, 300);
        check("boost in bar, absolute", line(data), "1 120 160" + rest);
        data = carData(cd, "boost");
        boost(data, 100f, 0f, 0);
        boost(data, 285f, 0f, 0);
        check("boost in kPa: the bar grows past its end", line(data), "1 185 185" + rest);
        data = carData(cd, "boost");
        boost(data, 0f, 0f, 0);
        boost(data, 1200f, 0f, 0);
        check("boost in mbar, over the outside air", line(data), "1 120 160" + rest);
        data = carData(cd, "boost");
        engine = 0;
        boost(data, 0f, 0f, 0);
        engine = 800;
        boost(data, 1.0f, 0f, 0);
        check("0 before the engine runs: still absolute", line(data), "1 0 160" + rest);
        engine = 1500;
        Maxima max = new Maxima();
        max.maxChargingAirPressure = 3.0f;
        max.maxOutputPower = 160;
        max.maxTorque = 580;
        data = carData(cd, "boost");
        send(data, "updateSemiStaticVehicleData", max, 1);
        boost(data, 1.0f, 10f, 0);
        boost(data, 1.5f, 80f, 0);
        check("the car's own maximum", line(data), "1 50 200" + rest);
        set(data, "want", "power");
        check("power asked for", line(data), "3 80 160" + rest);
        set(data, "want", "off");
        check("no bar asked for", line(data), none + rest);
        data = carData(cd, "boost");
        boost(data, 99999f, 10f, 50);
        boost(data, Float.NaN, 60f, 90);
        check("impossible pressures left out", line(data), none + rest);
        set(data, "want", "power");
        check("power: the usual end of the bar", line(data), "3 60 200" + rest);
        Fuel fuel = new Fuel();
        fuel.consumptionValue = 7.44f;
        Place place = new Place();
        send(data, "updateBCShortTermAverageConsumption1", fuel, 1);
        send(data, "updateSoPosPosition", place, 1);
        check("a height of 0 before any other is not known", line(data), "3 60 200 74 0 -99999");
        place.height = 187;
        send(data, "updateSoPosPosition", place, 1);
        check("consumption in tenths, altitude in steps of 5 m", line(data), "3 60 200 74 0 185");
        place.height = 188;
        send(data, "updateSoPosPosition", place, 1);
        check("altitude: a metre more does not make it jump", line(data), "3 60 200 74 0 185");
        place.height = 0;
        send(data, "updateSoPosPosition", place, 1);
        check("altitude: sea level", line(data), "3 60 200 74 0 0");
        fuel.state = 3;
        send(data, "updateSoPosPosition", place, 2);
        send(data, "updateBCShortTermAverageConsumption1", fuel, 1);
        check("not valid: no value", line(data), "3 60 200 -99999 0 -99999");

        // The consumption right now: from the car itself, or from the chart's running bar.
        Object nowData = carData(cd, "auto");
        Fuel nowFuel = new Fuel();
        nowFuel.consumptionValue = 6.26f;
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        check("the car sends its consumption right now", line(nowData), "5 63 200" + rest);
        nowFuel.consumptionUnit = 2;
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        check("per hour, standing", line(nowData), "6 63 200" + rest);
        nowFuel.consumptionUnit = 1;
        nowFuel.consumptionValue = 12.5f;
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        check("km/l", line(nowData), "5 80 200" + rest);
        // A US car: gallons an hour, and mpg from the start.
        nowData = carData(cd, "auto");
        check("no unit known yet", line(nowData), none + rest);
        Fuel far = new Fuel();
        far.consumptionUnit = 4;
        far.consumptionValue = 26f;
        send(nowData, "updateBCLongTermAverageConsumption1", far, 1);
        check("the unit, from the average the car has at once", line(nowData), none + " -99999 4 -99999");
        nowFuel.consumptionUnit = 5;
        nowFuel.consumptionValue = 0.4f;
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        check("gallons an hour, as litres", line(nowData), "6 15 200 -99999 4 -99999");
        send(nowData, "updateBCShortTermAverageConsumption1", far, 1);
        check("its average", line(nowData), "6 15 200 260 4 -99999");
        far.state = 0;
        far.consumptionUnit = 0;
        send(nowData, "updateBCShortTermAverageConsumption1", far, 1);
        check("no average for a moment: the unit stays", line(nowData), "6 15 200 -99999 4 -99999");
        // One value and no more: not the consumption right now, where there is a chart.
        nowData = carData(cd, "auto");
        High going = new High();
        going.vehicleSpeed = new Speed();
        going.vehicleSpeed.speedValue = 50f;
        nowFuel.consumptionUnit = 0;
        nowFuel.consumptionValue = 0f;
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        check("one 0.0, no chart: shown", line(nowData), "5 0 200" + rest);
        nowFuel.consumptionValue = 8f;
        chartNow(nowData, nowFuel, going, 8f);
        check("with a chart: the chart's", line(nowData), "5 80 200 80 0 -99999");
        far.state = 1;
        far.consumptionUnit = 4;
        send(nowData, "updateBCLongTermAverageConsumption1", far, 1);
        check("this start's average in the car's unit", line(nowData), "5 80 200 294 4 -99999");
        nowFuel.consumptionValue = 11f;
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        check("once it changes: the car's own", line(nowData).toString().startsWith("5 110 "), true);
        nowFuel.consumptionValue = 8f;
        strange(jar.loadClass("local.clustermap.FuelNow"));
        cold(jar.loadClass("local.clustermap.FuelNow"));
        missedAll(jar.loadClass("local.clustermap.FuelNow"));
        missed(jar.loadClass("local.clustermap.FuelNow"), 500, false);
        // Rolling before anything is measured: said to be an estimate.
        nowData = carData(cd, "auto");
        going.vehicleSpeed.speedValue = 0f;
        send(nowData, "updateDynamicVehicleInfoHighFrequent", going, 1);
        going.vehicleSpeed.speedValue = 50f;
        send(nowData, "updateDynamicVehicleInfoHighFrequent", going, 1);
        nowFuel.consumptionUnit = 1;
        nowFuel.consumptionValue = 1920f;
        send(nowData, "updateBCStatisticsTimeCurrentPeriodAC1", nowFuel, 1);
        check("an estimate: its own kind", line(nowData), "7 60 200" + rest);
        nowFuel.consumptionUnit = 0;
        nowFuel.consumptionValue = 8f;
        // The bar's end: the highest of the last 2 minutes, 20 to 40.
        nowData = carData(cd, "auto");
        Method lineAt = cd.getDeclaredMethod("line", long.class);
        lineAt.setAccessible(true);
        nowFuel.consumptionUnit = 0;
        float[][] ends = {{0, 8, 200}, {15, 26.5f, 265}, {60, 8, 265}, {90, 45, 400}, {130, 8, 400}, {180, 8, 400}, {205, 8, 400},
                {220, 8, 200}, {230, 23, 230}, {1200, 8, 200}};
        for (float[] e : ends) {
            nowFuel.consumptionValue = e[1];
            send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
            String end = "";                                // held for 5 seconds
            for (int k = -50; k <= 0; k++) end = lineAt.invoke(nowData, 1000000000L + (long) (e[0] * 1000) + k * 100L).toString().split(" ")[2];
            check("the bar's end after " + (int) e[0] + " s, " + e[1] + " l/100 km", end, String.valueOf((int) e[2]));
        }
        nowFuel.consumptionValue = 38f;                     // a kick of 3 seconds
        send(nowData, "updateBCCurrentConsumption1", nowFuel, 1);
        String kick = "";
        for (int k = 0; k < 30; k++) kick = lineAt.invoke(nowData, 1002000000L + k * 100L).toString().split(" ")[2];
        check("a short kick does not move the bar's end", kick, "200");
        nowFuel.consumptionUnit = 1;
        nowFuel.consumptionValue = 12.5f;
        nowData = carData(cd, "auto");
        send(nowData, "updateBCStatisticsTimeCurrentPeriodAC1", nowFuel, 1);
        check("the chart's average, not known what it means yet: an empty bar", line(nowData), "6 -99999 200" + rest);
        High rolling = new High();
        rolling.vehicleSpeed = new Speed();
        rolling.vehicleSpeed.speedValue = 50f;
        chartNow(nowData, nowFuel, rolling, 12.5f);
        check("the chart's average, driving", line(nowData), "5 80 200 80 0 -99999");
        rolling.vehicleSpeed.speedValue = 0f;
        send(nowData, "updateDynamicVehicleInfoHighFrequent", rolling, 1);
        check("and standing: litres an hour at once", line(nowData).toString().startsWith("6 ") && !line(nowData).toString().contains("6 -99999"), true);
        rolling.vehicleSpeed.speedValue = 50f;
        rolling.vehicleSpeed.speedUnit = 1;                 // a car in mph
        send(nowData, "updateDynamicVehicleInfoHighFrequent", rolling, 1);
        java.lang.reflect.Field chartOf = cd.getDeclaredField("chart");
        chartOf.setAccessible(true);
        java.lang.reflect.Field speedOf = chartOf.getType().getDeclaredField("speed");
        speedOf.setAccessible(true);
        check("50 mph is 80 km/h", Math.round(((Number) speedOf.get(chartOf.get(nowData))).floatValue()), 80);
        rolling.vehicleSpeed.speedUnit = 0;
        Class<?> fn = jar.loadClass("local.clustermap.FuelNow");
        stopStart(fn);
        rollAndGo(fn);
        for (int first = 0; first < 2; first++) {           // the bar's first value, or none in time: 20 at most
            Object f = get(carData(cd, "auto"), "chart");
            Method bar = fn.getDeclaredMethod("bar", float.class, long.class), value = fn.getDeclaredMethod("average", float.class, long.class);
            bar.setAccessible(true);
            value.setAccessible(true);
            bar.invoke(f, 24.33f, 1000000L);
            Method speed = fn.getDeclaredMethod("speed", float.class, long.class);
            speed.setAccessible(true);
            for (long t = 1000100L; first == 1 && t < 1009000L; t += 100) speed.invoke(f, 50f, t);
            value.invoke(f, first == 0 ? 20f : 19.99f, first == 0 ? 1000500L : 1009000L);
            check("after a bar of 24.33 the fade starts at 20", get(f, "before"), 20f);
        }
        drive(fn, "half an hour");
        // An A6 C7.5 (2026-12-28): "km/l", but l/100 km in hundredths.
        nowData = carData(cd, "auto");
        chartNow(nowData, nowFuel, rolling, 1920f);
        check("hundredths of l/100 km under the name of km/l", line(nowData), "5 192 200 192 0 -99999");
        set(get(nowData, "chart"), "before", 0.9f);         // or the fade would not allow it
        chartNow(nowData, nowFuel, rolling, 90f);
        check("and so is a small one after it", line(nowData), "5 9 200 9 0 -99999");
        Bar done = new Bar();
        done.averageConsumption.consumptionValue = 1559f;
        done.valueCounter.value = 2;
        send(nowData, "updateBCStatisticsTimeAC1", done, 1);
        check("a finished bar as the car says it, in the log", new String(java.nio.file.Files.readAllBytes(
                java.nio.file.Paths.get(a[2] + ".cardatalog"))).contains("a bar finished, 1559.0 unit 0 state 1, bar 2"), true);
        check("the car's last bar, kept from before: not the start of one", bars(cd, done, 0), 0);
        check("the next is", bars(cd, done, 1), 1);
        nowData = carData(cd, "auto");
        nowFuel.consumptionValue = 1920f;
        send(nowData, "updateDynamicVehicleInfoHighFrequent", rolling, 1);
        send(nowData, "updateBCStatisticsTimeCurrentPeriodAC1", nowFuel, 1);
        nowFuel.consumptionValue = 90f;
        send(nowData, "updateBCStatisticsTimeCurrentPeriodAC1", nowFuel, 1);
        set(get(nowData, "chart"), "dist", 0.5);
        check("the average of this start while the car keeps its own", line(nowData).toString().replaceAll("^(\\S+ ){3}(\\S+ \\S+) .*$", "$2"), "9 0");
        nowData = carData(cd, "auto");
        chartNow(nowData, nowFuel, rolling, 12.5f);
        chartNow(nowData, nowFuel, rolling, 125f);
        check("a car that means km/l", line(nowData), "5 8 200 8 0 -99999");
        Method write = cd.getDeclaredMethod("write", long.class);
        write.setAccessible(true);
        write.invoke(data, 1000L);
        check("the file: its number at both ends",
                new String(java.nio.file.Files.readAllBytes(carState.toPath())).trim(), "1 3 60 200 -99999 0 -99999 1");
        Object carDsi = stock.loadClass("org.dsi.ifc.base.DSIBase").getDeclaredConstructor().newInstance();
        ((Object[]) get(data, "dsi"))[0] = carDsi;
        Method carOff = cd.getDeclaredMethod("unsubscribe");
        carOff.setAccessible(true);
        carOff.invoke(data);
        check("car data off: its calls let go", get(carDsi, "calls").toString().trim(), "clear 14 clear 17");
        check("car data off: its file is gone", carState.exists(), false);
        check("car data off: values forgotten", line(data), none + rest);

        if (fails > 0) {
            System.out.println(fails + " failed");
            System.exit(1);
        }
        System.out.println("SPEEDBADGE_LOGIC_OK");
    }
}
JAVA
javac -nowarn -d "$T" "$T/Run.java"
java -cp "$T" Run "$T/fakes" "$JAR" "$T/speedbadge.log"
