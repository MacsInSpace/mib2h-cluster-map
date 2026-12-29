package local.clustermap;

/**
 * mib-cluster-map: when the running bar of the consumption chart began, for a
 * unit that was started after it (FuelNow).
 *
 * The car says so only at the next bar, up to five minutes later. But its value
 * is faded in with the bar's age (see FuelNow), so with an age and a way driven
 * before the start taken for granted, the value gives the litres used so far.
 * With the wrong ones those litres do not go with how the car was driven. So
 * all of them are tried (AGE_MS apart, WAYS), each against the litres the speed
 * makes likely (FuelNow.guess(), any engine: a factor and the litres before the
 * start are free), and it counts how far off the car's own value would be.
 *
 * Often many ages fit about as well. That does not matter as long as they all
 * say the same about the consumption of the last 10 seconds: only then is the
 * best one used, else nothing. A start in the middle of a bar with the engine
 * long idling is not found out this way (three of four drives, 2026-12-29).
 *
 * The search is done a few ages at a time (step()): the unit is slow, and the
 * car's values come in on the HMI's own thread, which must not wait for it.
 */
final class MissedBar {
    private static final long EVERY_MS = 2000L, FIT_MS = 4000L, FIRST_MS = 30000L, BAR_MS = 300000L, AGE_MS = 4000L, LAST_MS = 10000L;
    private static final double[] WAYS = {0, .03, .07, .12, .2, .3, .45, .7, 1, 1.4, 1.9, 2.5, 3.2, 4, 5, 6.5};     // km
    private static final double FASTEST = 130;          // km/h on average before the start
    private static final double GOOD = 0.1, BAD = 0.3; // l/100 km the car's value may be off, to be used and to stay so
    private static final double NEAR = 1.3, NEAR_BY = 0.005, SAME = 2;     // which others are as good; l/100 km they may differ
    private static final double FEW_KM = 0.03, MOVED_KM = 0.1;
    private static final int SIZE = 160, MOST = 75, NEARLY = 60, TWICE = 2, AT_ONCE = 5;

    private final long[] at = new long[SIZE];
    private final double[] value = new double[SIZE], km = new double[SIZE], likely = new double[SIZE];
    private int n, sure;
    private int upto, age;              // the search under way: its samples, how many ages are done
    private final double[] all = new double[(int) (BAR_MS / AGE_MS) * WAYS.length];
    private long fitAt;

    /** The answer: when the bar began and the km before the first sample; valid once found() was true. */
    long began;
    double way;
    private double off;

    /** The car's value, the way and the likely litres since the start. */
    void add(long now, double v, double d, double litres) {
        if (n > 0 && now - at[n - 1] < EVERY_MS || n == SIZE) return;
        at[n] = now;
        value[n] = v;
        km[n] = d;
        likely[n++] = litres;
        if (upto > 0 || now - at[0] < FIRST_MS || now - fitAt < FIT_MS || d < MOVED_KM) return;
        fitAt = now;
        upto = n;
        age = 0;
    }

    /** A little of the search. Whether there is a new answer. */
    boolean step(double before) {
        if (upto == 0) return false;
        for (int i = age * WAYS.length; i < all.length && i < (age + AT_ONCE) * WAYS.length; i++) {
            long old = (i / WAYS.length + 1) * AGE_MS;
            all[i] = WAYS[i % WAYS.length] * 3600000.0 / old > FASTEST || at[upto - 1] - at[0] + old > BAR_MS + AGE_MS ? Double.MAX_VALUE
                    : miss(at[0] - old, WAYS[i % WAYS.length], before, upto);
        }
        age += AT_ONCE;
        if (age * WAYS.length < all.length) return false;
        sure = choose(before) ? sure + 1 : 0;
        upto = 0;
        return sure >= TWICE;
    }

    /** Whether the answer in use does not go with the car's values any more. */
    boolean wrong(double before) {
        return n > 0 && miss(began, way, before, n) > BAD;
    }

    /** The unit's clock was set. */
    void shift(long by) {
        for (int i = 0; i < n; i++) at[i] += by;
        began += by;
        fitAt += by;
    }

    private boolean choose(double before) {
        double best = Double.MAX_VALUE;
        int which = -1;
        for (int i = 0; i < all.length; i++) {
            if (all[i] >= best) continue;
            best = all[i];
            which = i;
        }
        if (which < 0 || best > GOOD) return false;
        /* do the others that are about as good say the same? */
        double lowest = Double.MAX_VALUE, highest = -Double.MAX_VALUE, most = best * NEAR + NEAR_BY;
        int near = 0;
        for (int i = 0; i < all.length; i++) {
            if (all[i] > most) continue;
            double u = lately(at[0] - (i / WAYS.length + 1) * AGE_MS, WAYS[i % WAYS.length], before);
            lowest = Math.min(lowest, u);
            highest = Math.max(highest, u);
            near++;
        }
        if (near > NEARLY || highest - lowest > SAME) return false;
        began = at[0] - (which / WAYS.length + 1) * AGE_MS;
        way = WAYS[which % WAYS.length];
        off = best;
        /* between the steps */
        double byWay = Math.max(0.03, way * 0.2);
        for (long by = AGE_MS / 2; by >= 500L; by /= 2, byWay /= 2) {
            long a = began;
            double w = way;
            for (int i = 0; i < 9; i++) {
                double tryWay = Math.max(0, w + (i / 3 - 1) * byWay), m = miss(a + (i % 3 - 1) * by, tryWay, before, upto);
                if (a + (i % 3 - 1) * by >= at[0] || m >= off) continue;
                off = m;
                began = a + (i % 3 - 1) * by;
                way = tryWay;
            }
        }
        return true;
    }

    /* How far the car's values are off what they would be, l/100 km. */
    private double miss(long bar, double w, double before, int n) {
        int step = n > MOST ? 2 : 1, used = 0;
        double aa = 0, ab = 0, bb = 0, ay = 0, by = 0, yy = 0;
        for (int i = (n - 1) % step; i < n; i += step) {
            double d = w + km[i];
            if (d < FEW_KM) continue;
            double f = FuelNow.fadeAt(at[i] - bar), a = 100 * f / d, b = a * likely[i], y = value[i] - before + f * before;
            aa += a * a;
            ab += a * b;
            bb += b * b;
            ay += a * y;
            by += b * y;
            yy += y * y;
            used++;
        }
        double under = aa * bb - ab * ab;
        if (used < 8 || !(under > 1e-12 * aa * bb)) return Double.MAX_VALUE;
        double first = (ay * bb - by * ab) / under, k = (by * aa - ay * ab) / under;
        double rest = Math.max(0, yy - first * ay - k * by) / used;
        /* an engine unlike any other, and fuel put back, are unlikely */
        double odd = k < 0.6 ? 0.6 - k : k > 1.6 ? k - 1.6 : 0, back = first < 0 ? first * 20 : 0;
        return Math.sqrt(rest) + (odd * odd + back * back) * 0.05;
    }

    /* What it makes of the last seconds, l/100 km (below 30 km/h as at 30: hardly any way there). */
    private double lately(long bar, double w, double before) {
        int last = upto - 1, first = last;
        while (first > 0 && at[last] - at[first] < LAST_MS) first--;
        double hours = (at[last] - at[first]) / 3600000.0, d = km[last] - km[first];
        return (litres(first, last, bar, w, before)) / Math.max(d, 30 * hours) * 100;
    }

    /* Used from one sample to the other, by the slope through all in between. */
    private double litres(int first, int last, long bar, double w, double before) {
        double sx = 0, sy = 0, xx = 0, xy = 0, m = last - first + 1;
        for (int i = first; i <= last; i++) {
            double x = (at[i] - at[first]) / 1000.0, f = FuelNow.fadeAt(at[i] - bar);
            double y = (before + (value[i] - before) / f) * (w + km[i]) / 100;
            sx += x;
            sy += y;
            xx += x * x;
            xy += x * y;
        }
        double under = m * xx - sx * sx;
        return under <= 0 ? 0 : (m * xy - sx * sy) / under * (at[last] - at[first]) / 1000.0;
    }
}
