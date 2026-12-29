package local.clustermap;

/**
 * mib-cluster-map: the consumption right now, for Car data's bar, on a car
 * that does not send one.
 *
 * An A6/A7 C7.5 leaves DSICarKombi's "current consumption" empty but sends,
 * about twice a second, a value for the running bar of Audi's consumption
 * chart (attribute 49; attribute 53 comes when a bar is finished, every five
 * minutes). That value is not the bar's average A: the car fades A in over
 * the finished bar's P with the square of the time s since the bar began,
 *   value = P + (A - P) * (s / 300)^2
 * where P is never more than 20 (a bar of 24.33 was followed by 20.00).
 * (22 and 15 minutes of driving, 2026-12-28: eight stops then give 0.9 to 1.5
 * litres an hour; with the engine on and no metre driven, where A is at its
 * ceiling, a free fit gives the power 2.00). So A can be had back, and with D,
 * the bar's distance from the speed, A x D is what the bar has used so far.
 * What the last second or two added to it is the consumption: litres an hour,
 * and over the way l/100 km. With the engine off (start-stop) nothing is
 * added: 0.
 *
 * In a bar's first START_MS a hundredth in the value is too much fuel, and in
 * its first metres a metre is. There bridge() guesses from the speed, how it
 * changes and how far off that guess was just before; standing, the last
 * idling stays. It is not known (NONE) only
 *  - until the first bar change when the unit starts in the middle of a bar:
 *    neither its age nor its distance is known. But a value that jumps up is
 *    a new start of the chart, without a fade, from there on. And MissedBar
 *    may find out when it began from the values themselves;
 *  - in the first metres after that.
 * Rolling, the bare guess stands in there (estimated()): the player shows it as
 * "about". Over 10 seconds half of them are within 1.2 to 2.9 l/100 km (four drives).
 *
 * Moving off, a second's fuel has hardly any way to be spread over (99.9 at
 * every light), and rolling to a stop the engine idles again below some
 * 15 km/h. So at low speed and after a stop the number is over the last
 * METRES instead of the last second. Rolling without fuel, a single step in
 * the car's value does not count as fuel, but idling adds up and does.
 *
 * Another car's chart may not fade, or fade over another time. Such a value
 * would be taken for almost nothing or for far too much, so every value is
 * held against what the fade allows (fits()): no less than no fuel, no more
 * than MOST_LPH since the bar began. One outside that, and nothing is shown
 * (NONE) until a whole TRUST_MS of a bar has fitted.
 *
 * It also adds up what all bars used and how far they went, for a car that
 * keeps its own average since the start to itself.
 */
final class FuelNow {
    static final int NONE = CarData.NONE;
    private static final long BAR_MS = 300000L, LATE_MS = 20000L, START_MS = 18000L, GAP_MS = 5000L, SAMPLE_MS = 700L;
    private static final long AGE_MS = 500L;            // the bar is this much older than attribute 53 says
    private static final long SECOND_MS = 1000L, LATE_BY_MS = 150L, LONG_MS = 4000L, STOP_MS = 5000L, BRIDGE_MS = 30000L;
    private static final double START_KM = 0.1, FEW_KM = 0.03, TRIP_KM = 0.3;
    private static final float STANDING = 3f, CEILING = 600f, JUMP = 50f, MOST = 20f;
    /* An A6 3.0 TDI's litres an hour, fitted on 36 minutes of driving: idling, for each
       km/h, for each km/h times km/h a second gained; it idles at least up to IDLES km/h. */
    private static final double IDLE = 1.3, PER_KMH = 0.034, PER_GAIN = 0.040, IDLES = 50;
    private static final double WAY = 20, STEPS = 4;     // m for each ml that a step in the value is; how many of them count as noise
    private static final double NOTHING = 0.4, FEW = 1.2, GAIN = 1, LOSS = -1.8;    // l/h; l/100 km; km/h a second
    /* Below FAST km/h the way counts, not the time: over the last METRES or so after a
       stop, ROLLING_M else, all of it below SLOW. */
    private static final double METRES = 10, ROLLING_M = 5, SLOW = 15, FAST = 30;
    private static final double START_M = 40;  // and after a stop for so many metres, less and less
    private static final double LEAP = 25;      // km/h from one speed to the next: no car does that
    private static final double SURE = 3;       // half steps of the value to be used in all before rolling without fuel is over
    private static final double MOST_LPH = 150, MOST_VALUE = 655.35, OFF_BY = 0.1, STEP = 0.0015;
                                                        // OFF_BY: l/100 km, the value's rounding; the A6 fades in steps of 0.001
    private static final long JUDGE_MS = 5000L, TRUST_MS = 120000L;     // before JUDGE_MS the old bar's value may still come
    private static final int SIZE = 32;
    private static final int UNKNOWN = 0, FADED = 1, PLAIN = 2;     // how the running bar's value is meant

    private final double[] used = new double[SIZE], km = new double[SIZE];  // litres and km in this bar
    private final long[] at = new long[SIZE];
    private int n, from;                // samples ever, the last SIZE are kept; the first of this stretch
    private int kind = UNKNOWN;
    private long barAt;                 // when it began
    private float before = -1f;         // the finished bar's average
    private double dist;                // km in this bar
    private double allKm, allUsed;      // the bars before it
    private float speed, value = -1f;
    private boolean standing = true, began;     // began: the bar's first value is still to come
    private long movedAt, sampledAt, stoodAt, spokeAt;
    private double slow;                // the speed a moment ago, for its change
    private double off, lastly;         // the last measured l/h: how far from the guess, and itself
    private long knownAt;               // when that was
    private boolean coasting;           // no fuel then, and not faster since
    private boolean strange, oddBar;    // a value the fade does not allow: not a chart as above; in this bar
    private MissedBar missed = new MissedBar();     // until the first bar change
    private boolean found;              // the running bar's begin is from there
    private float stored = -1f;         // the finished bar's average, as the car had kept it
    private double likely, wayBefore;   // litres since the start by the speed alone; km in this bar before the start

    /** The last finished bar's average, which the car says at the start: not when it was. */
    synchronized void last(float a) {
        if (kind == UNKNOWN && a >= 0f) stored = Math.min(a, MOST);
    }

    /** The speed, in km/h. */
    synchronized void speed(float v, long now) {
        move(now);
        float old = speed;
        speed = v >= 0f && v < 400f ? v : 0f;
        if (spokeAt == 0 || Math.abs(speed - old) > LEAP) slow = speed;     // the unit started on the way: it did not speed up
        /* it comes once a second, so half of the change was already driven */
        if (spokeAt != 0 && now > spokeAt && now - spokeAt <= 1500L) dist += (speed - old) * (now - spokeAt) / 7200000.0;
        spokeAt = now;
        if (speed < STANDING != standing) {
            standing = !standing;
            stoodAt = now;
        }
    }

    /** The running bar's value, l/100 km. */
    synchronized void average(float a, long now) {
        move(now);
        boolean fits = fits(a, now);
        if (!fits && found) {           // it was not that begin after all
            lose();
            fits = true;
        }
        if ((kind == UNKNOWN || !fits) && value >= 0f && a > JUMP && a > 3 * value) {
            kind = PLAIN;
            missed = null;
            dist = 0;
            n = from = 0;
        } else if (!fits) {
            strange = oddBar = true;
        } else if (kind == FADED && !oddBar && now - barAt > TRUST_MS) {
            strange = false;
        }
        /* the bar's first value is the one the fade starts from */
        if (began && now - barAt < 2000L) before = a;
        began = false;
        value = a;
        sample(now);
        if (missed == null || stored < 0f || spokeAt == 0) return;
        missed.add(now, value, dist - wayBefore, likely);
        if (found && missed.wrong(stored)) lose();
    }

    /* The running bar began before the unit did: when? */
    private void seek() {
        if (missed == null || !missed.step(stored)) return;
        dist += missed.way - wayBefore;
        wayBefore = missed.way;
        barAt = missed.began + AGE_MS;
        before = stored;
        kind = FADED;
        if (!found) n = from = 0;
        found = true;
        /* what the last samples were worth is another now */
        for (int i = Math.max(from, n - SIZE); i < n; i++) {
            km[i % SIZE] = missedKm[i % SIZE] + wayBefore;
            used[i % SIZE] = Math.max(0, before + (missedValue[i % SIZE] - before) / fade(at[i % SIZE])) * km[i % SIZE] / 100;
        }
    }

    private void lose() {
        found = false;
        kind = UNKNOWN;
        dist -= wayBefore;
        wayBefore = 0;
        knownAt = 0;                    // an estimate again
        n = from = 0;
    }

    private final double[] missedValue = new double[SIZE], missedKm = new double[SIZE];    // of the samples, while found

    /** A bar is finished with average a (negative: not said), the next one begins. */
    synchronized void bar(float a, long now) {
        move(now);
        if (found) {
            found = false;
            kind = UNKNOWN;
            dist -= wayBefore;
            wayBefore = 0;
        }
        missed = null;
        long age = now - barAt;
        boolean whole = kind != FADED || Math.abs(age - BAR_MS) < LATE_MS;
        double last = strange || whole && a >= 0f ? a : now(now);
        if (last >= 0 && last < CEILING) {
            allKm += dist;
            allUsed += last * dist;
        }
        before = Math.min(a >= 0f ? a : value, MOST);
        kind = before >= 0f ? FADED : UNKNOWN;
        began = true;
        oddBar = false;
        barAt = now;
        dist = 0;
        n = from = 0;
    }

    /** What all of it used, l/100 km in tenths; NONE before TRIP_KM. */
    synchronized int trip(long now) {
        double a = now(now), d = allKm, u = allUsed;
        if (!strange && a >= 0 && a < CEILING && (kind != FADED || now - barAt >= START_MS)) {
            d += dist - wayBefore;
            u += a * (dist - wayBefore);
        }
        return d < TRIP_KM ? NONE : round(u / d);
    }

    /** Whether the speed is that of a car standing. */
    synchronized boolean standing() {
        return standing;
    }

    /** Faster than creeping along, where a litre an hour is already dozens of l/100 km. */
    synchronized boolean rolling() {
        return speed >= 10f;
    }

    /** Whether the car sends the chart at all. */
    synchronized boolean sent() {
        return value >= 0f;
    }

    /** Tenths of l/100 km, or of litres an hour while standing; NONE when not known. */
    synchronized int tenths(long now) {
        move(now);
        seek();
        if (value >= 0f && now - sampledAt >= SAMPLE_MS) sample(now);   // it comes only when it changes
        double v = speed, hour = measured();
        long dt = Math.min(Math.max(now - shownAt, 0), 1000L);
        shownAt = now;
        guessed = hour < 0;
        if (guessed) {
            hour = bridge(now);
            cold = hour < 0 && cold(now);
            if (cold) hour = gain() < LOSS && speed > 20 ? 0 : guess();
            if (hour < 0) return NONE;
        } else {
            cold = false;
            v = Math.max(way, STANDING);
            off += (hour - guess() - off) * 0.1;
            lastly = hour;
            knownAt = now;
            coasting = !standing && hour < Math.max(NOTHING, speed * FEW / 100);
        }
        if (standing) {
            sinceStop = 0;
            return round(hour);
        }
        /* Moving off or rolling to a stop, a metre is hardly any way for the fuel of a second: there it is
           what the last metres took, those before the stop too, without what was used standing. */
        double m = Math.max(speed, 1) * dt / 3600.0, old = Math.exp(-m / (sinceStop < START_M ? METRES : ROLLING_M)), all = hour / v * 100;
        metres = metres * old + m;
        sinceStop += m;
        burnt = burnt * old + Math.min(hour * dt / 3600.0, m * 2);
        double part = Math.max(0, Math.min(1, Math.max((FAST - speed) / (FAST - SLOW), 1.5 - 1.5 * sinceStop / START_M)));
        return round(metres < 1 ? all : all + (burnt / metres * 100 - all) * part);
    }

    /** Whether the chart is one this class cannot read. */
    synchronized boolean strange() {
        return strange;
    }

    /** Whether the last answer was a guess. */
    synchronized boolean guessed() {
        return guessed;
    }

    /** Whether it was a guess with nothing measured before it: only about right. */
    synchronized boolean estimated() {
        return guessed && cold;
    }

    /* Rolling, and the first measured value is still to come, from a car that sends the
       chart: the first bar change is due by then. */
    private boolean cold(long now) {
        return knownAt == 0 && value >= 0f && !strange && !standing && now - firstAt < BAR_MS + LATE_MS + START_MS;
    }

    private boolean guessed, cold;
    private long firstAt;               // when anything came first
    private long shownAt;
    private double rolled;              // litres in this bar when rolling without fuel began
    private double sinceStop = START_M; // metres
    private double metres, burnt;       // the last metres driven and their fuel in ml, older ones count less
    private double way;                 // km/h in the window
    private long took;                  // its length

    /* Litres an hour just now; negative when not known. */
    private double measured() {
        if (n < 2) return -1;
        long end = at[(n - 1) % SIZE];
        double ml = 0.05 * dist / fade(end);    // what half a hundredth in the car's value is in fuel
        if (standing) {                         // soon there, and to see the engine go off and on
            long most = Math.max(STOP_MS, Math.min(2 * STOP_MS, (long) (ml * 10000)));
            return slope(Math.max(2 * SECOND_MS, Math.min(most, end - stoodAt + SECOND_MS)));
        }
        double calm = slope(LONG_MS), quick = slope(Math.max(SECOND_MS,
                Math.min(LONG_MS, (long) (ml * WAY * 3600 / Math.max(speed, STANDING)))));
        if (calm < 0 || quick < 0) return quick;
        /* the quick one as far as it differs by more than those steps */
        /* rolling without fuel: one step in the value does not end that, but idling adds up */
        double all = used[(n - 1) % SIZE];
        if (!coasting || all < rolled) rolled = all;
        if (coasting && gain() <= GAIN && (all - rolled) * 1000 < SURE * ml) return 0;
        double by = (quick - calm) / Math.max(0.1, STEPS * ml * 3600000.0 / 1000 / took);
        return calm + (quick - calm) * Math.min(1, by * by);
    }

    /* The slope through the samples of the last ms, litres an hour; negative without enough of them. */
    private double slope(long ms) {
        int last = n - 1, first = last;
        long end = at[last % SIZE];
        while (first > from && first > n - SIZE && end - at[first % SIZE] < ms - LATE_BY_MS) first--;
        long t = end - at[first % SIZE];
        if (t < SECOND_MS - LATE_BY_MS) return -1;
        took = t;
        way = (km[last % SIZE] - km[first % SIZE]) * 3600000.0 / t;
        double sx = 0, sy = 0, xx = 0, xy = 0, m = last - first + 1;
        for (int i = first; i <= last; i++) {
            double x = (at[i % SIZE] - at[first % SIZE]) / 3600000.0, y = used[i % SIZE] - used[first % SIZE];
            sx += x;
            sy += y;
            xx += x * x;
            xy += x * y;
        }
        double below = m * xx - sx * sx;
        return below <= 0 ? -1 : Math.max(0, (m * xy - sx * sy) / below);
    }

    /* The speed's change, km/h a second. */
    private double gain() {
        return (speed - slow) / 1.5;
    }

    private double guess() {
        double x = IDLE + PER_KMH * speed + PER_GAIN * speed * gain();
        return standing ? IDLE : Math.max(speed < IDLES ? IDLE : 0, x);
    }

    /* Where it cannot be measured: litres an hour, negative when there is nothing to go by. */
    private double bridge(long now) {
        if (knownAt == 0 || kind == UNKNOWN || strange) return -1;
        if (gain() > GAIN) coasting = false;
        if (standing) {
            /* a bar begun at a standstill: its average is at the ceiling with the engine on, not with it off */
            double a = now(now);
            if (dist < FEW_KM && a >= CEILING / 3 && value > before + 0.3f) return Math.max(lastly, IDLE);
            if (dist < FEW_KM && now - barAt >= START_MS && a <= before) return 0;
            return knownAt >= stoodAt ? lastly : IDLE;
        }
        if (now - Math.max(knownAt, stoodAt) > BRIDGE_MS) return -1;
        if (coasting || gain() < LOSS && speed > 20) return 0;
        return Math.max(0, guess() + off * Math.exp((knownAt - now) / 20000.0));
    }

    /** For the log: what went in. */
    synchronized String in(long now) {
        double a = now(now);
        return new StringBuffer(64).append(Math.round(value * 100f) / 100f).append(" over ")
                .append(Math.round(dist * 1000) / 1000f).append(" at ").append(Math.round(speed)).append(", ")
                .append(found ? "found " : "").append(kind == FADED ? String.valueOf((now - barAt) / 1000) : kind == PLAIN ? "plain" : "?")
                .append(" s, really ").append(a < 0 ? "-" : String.valueOf(Math.round(a * 100) / 100f)).toString();
    }

    private static int round(double v) {
        return (int) Math.round(Math.max(0, Math.min(99.9, v)) * 10);
    }

    private double fade(long now) {
        return kind != FADED ? 1 : fadeAt(now - barAt + AGE_MS);
    }

    /** How much of a bar's own average is in the car's value, that long after it began. */
    static double fadeAt(long ms) {
        double s = Math.max(0, Math.min(1, ms / (double) BAR_MS));
        return Math.max(1e-6, s * s);
    }

    /* Whether a faded bar can have the value a now. */
    private boolean fits(float a, long now) {
        long s = now - barAt;
        if (kind != FADED || began || s < JUDGE_MS || s > BAR_MS) return true;
        double most = dist <= 0 ? MOST_VALUE : Math.min(MOST_VALUE, Math.max(before, MOST_LPH * s / 36000.0 / dist));
        double late = fade(now + SECOND_MS) + STEP;
        return a >= before * (1 - late) - OFF_BY && a <= before + (most - before) * late + OFF_BY;
    }

    /* The running bar's own average; negative when there is none. */
    private double now(long now) {
        if (value < 0f) return -1;
        return kind == FADED ? Math.max(0, before + (value - before) / fade(now)) : value;
    }

    private void move(long now) {
        long dt = now - movedAt;
        if (movedAt == 0) firstAt = now;
        if (movedAt != 0 && (dt < 0 || dt > GAP_MS)) {      // the unit's clock was set
            barAt += dt;
            stoodAt += dt;
            if (knownAt != 0) knownAt += dt;
            firstAt += dt;
            if (missed != null) missed.shift(dt);
            n = from = 0;
        } else if (movedAt != 0) {
            dist += speed * dt / 3600000.0;
            if (missed != null) likely += (gain() < LOSS && speed > 20 ? 0 : guess()) * dt / 3600000.0;
            slow += (speed - slow) * Math.min(1, dt / 1500.0);
        }
        movedAt = now;
    }

    private void sample(long now) {
        sampledAt = now;
        double a = now(now);
        boolean known = kind == PLAIN || kind == FADED && now - barAt >= START_MS && now - barAt <= BAR_MS + LATE_MS;
        if (!known || strange || dist < (kind == PLAIN ? START_KM : FEW_KM) || a >= CEILING) {
            n = from = 0;
            return;
        }
        used[n % SIZE] = a * dist / 100;
        km[n % SIZE] = dist;
        missedValue[n % SIZE] = value;
        missedKm[n % SIZE] = dist - wayBefore;
        at[n % SIZE] = now;
        n++;
    }
}
