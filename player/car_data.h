/*
 * Car data over the phone's map: the consumption right now as a bar with its
 * number, the average since the start and the altitude.
 *
 * CLUSTERMAP_CAR_DATA=1 draws it, in one of two styles
 * (CLUSTERMAP_CAR_DATA_STYLE):
 *   1  round: the bar follows a dial's edge, the values beside it. Left of
 *      the window's middle it follows a dial on its left, right of it the
 *      picture is mirrored for a dial on its right;
 *   2  horizontal: the values in a row, a straight bar under them, for any
 *      cockpit with room above or below;
 *   0  (default) the window's own: round on the A6/A7 C7.5, else horizontal.
 * No background, so the map stays visible. Two looks: white with a dark
 * shadow on a dark map, dark with a light glow on a light one;
 * the map's own brightness under it decides (badge_map_luma), as for the speed badge.
 *
 * The bar is a faint track, green to 5 l/100 km, yellow at 10 and red from 15. It
 * ends at the highest consumption of the last 2 minutes (CarData), at least 20 and at most
 * 40, with a mark at every 5; when the end moves, bar, marks and colours glide
 * along together. Its number is beside it; standing, the bar is empty and the number
 * is what the engine uses in an hour (l/h). Both are empty while the jar does not
 * know. New values come about once a second, so the bar glides to each one. It runs up
 * and back once when it first shows, like a needle at the start. It can show
 * boost, power or torque instead, on a car that sends them: then the number
 * shows only while there is some, and a mark holds the highest of the last
 * seconds.
 *
 * Where the car's average is in mpg or km/l, more is better, so the bar is the
 * other way round: 0 to 50 mpg (UK 60, 20 km/l), longer the further a gallon
 * goes, all of it red to 15 l/100 km, yellow at 10 and green from 5; rolling it
 * is full and says 99. With mpg the altitude is in feet and standing in gal/h.
 *
 * Where the data comes from: ClusterMapSpeed.jar's CarData writes CAR_STATE,
 * one line "seq kind value full consumption unit altitude seq" (CarData.java
 * says more). A value the car does not send shows as "--" for CAR_WAIT_US
 * and is then left out; with nothing sent at all there is nothing on the map.
 *
 * Placed as the speed badge and the route tile: CAR_PLACE from the green
 * menu's knob mode (SpeedPlace), the settings, else the window's own place;
 * the player writes CAR_WHERE. While the knob moves it (CAR_MOVE) values not
 * known are samples, so it can be placed at a standstill.
 *
 *   CLUSTERMAP_CAR_DATA          1 on
 *   CLUSTERMAP_CAR_DATA_STYLE    1 round, 2 horizontal, 0 the window's own
 *   CLUSTERMAP_CAR_DATA_BAR      auto (consumption), boost, power, torque (the jar's), off (here too)
 *   CLUSTERMAP_CAR_DATA_SIZE     height in window pixels, 0 = the place's
 *   CLUSTERMAP_CAR_DATA_LEFT / _RIGHT / _TOP / _BOTTOM   gaps, -1 = the place's
 *
 * OpenGL paths only, as the badge. Needs badge.h and route_tile.h before it.
 */
/* g_carOn (CLUSTERMAP_CAR_DATA) is with the decoder's settings in opengl_gpu.cc. */
static int g_carStyle = 0, g_carSize = 0, g_carLeft = -1, g_carRight = -1, g_carTop = -1, g_carBottom = -1;
static bool g_carNoBar = false;          /* CLUSTERMAP_CAR_DATA_BAR=off */
static bool g_carFailed = false;

#define CAR_STATE "/tmp/clustermap-cardata.state"
#define CAR_PLACE "/tmp/clustermap-cardata.place"
#define CAR_WHERE "/tmp/clustermap-cardata.where"
#define CAR_MOVE "/tmp/clustermap-cardata.move"
#define CAR_ROUND 1
#define CAR_FLAT 2
#define CAR_STALE_S 10                    /* CarData writes at least every 2 s */
#define CAR_READ_US 100000ULL
#define CAR_SLOW_US 250000ULL             /* place, move */
#define CAR_SAMPLE_US 500000ULL
#define CAR_WAIT_US 30000000ULL           /* "--" this long, then left out */
#define CAR_SWEEP_US 1500000ULL
#define CAR_PEAK_US 4000000ULL
#define CAR_NUMBER_US 2000000ULL
#define CAR_END_S 0.2f                    /* the pace at which the bar's end moves */
#define CAR_MIN 30                        /* SpeedPlace has the same limits */
#define CAR_MAX 240
#define CAR_NONE (-99999)
#define CAR_WIDTH(style, h) ((style) == CAR_ROUND ? (h) * 4 / 5 : (h) * 6)

/* The window's own places. 800x298: the Audi MOST cockpit (A6/A7 C7.5): round
 * along the rev counter, a circle about (-116, 273) with radius 289 in the
 * window's pixels (measured on a photo, 2026-12-27), under the traffic sign's
 * box (down to 105); horizontal above the cockpit's street label (from 254).
 * The size is the smaller of the two styles' own in any other window. */
struct CarPlace { int winW, winH, style; int size[2], left[2], top[2]; };
static const CarPlace kCarPlaces[] = {
    { 800, 298, CAR_ROUND, { 142, 36 }, { 135, 186 }, { 113, 210 } },
};

/* What CarData says; kind 0 none, 1 boost 1/100 bar, 2 percent, 3 kW, 4 Nm,
 * 5 consumption right now, l/100 km in tenths, 6 the same while standing, l/h
 * in tenths, 7 as 5 but only estimated; altitude in metres. */
#define CAR_NOW 5
#define CAR_HOUR 6
#define CAR_ABOUT 7
struct CarValues { int kind, value, full, fuel, fuelUnit, altitude; };
static const CarValues kCarNothing = { 0, CAR_NONE, CAR_NONE, CAR_NONE, 0, CAR_NONE };
static const CarValues kCarSample = { CAR_NOW, 58, 200, 74, 0, 185 };
static CarValues g_car = { 0, CAR_NONE, CAR_NONE, CAR_NONE, 0, CAR_NONE };
static bool g_carHave = false, g_carMoving = false, g_carLive = false, g_carDay = false;
static int g_carLiveGap[4] = { -1, -1, -1, -1 }, g_carLiveSize = 0;
static int g_carWhere[7] = { -1, -1, -1, -1, -1, -1, -1 };
static uint64_t g_carReadUs = 0, g_carSlowUs = 0, g_carSampledUs = 0;

/* The bar as it moves. */
static float g_carAt = 0.0f, g_carGoal = 0.0f, g_carPeak = 0.0f, g_carGlide = 0.15f;   /* at, goal: in the value's unit */
static float g_carEnd = 0.0f, g_carEndMid = 0.0f;    /* the value at the bar's end, on its way to CarValues.full */
static int g_carEndKind = -1;
static uint64_t g_carFrameUs = 0, g_carGoalUs = 0, g_carPeakUs = 0, g_carNumberUs = 0, g_carShownUs = 0;

/* ---- the shape of the bar ------------------------------------------------ */

/* All in the picture's own pixels, from its top left; u runs from the bar's
 * start (0, bottom or left) to its end (1). */
struct CarShape { int style, w, h; bool mirror; float cx, cy, r, a0, a1, x0, x1, y, half; };

static CarShape car_shape(int style, int w, int h, bool mirror) {
    CarShape s;
    memset(&s, 0, sizeof s);
    s.style = style; s.w = w; s.h = h; s.mirror = mirror && style == CAR_ROUND;
    const float k = style == CAR_ROUND ? h / 142.0f : h / 36.0f;
    s.half = 3.5f * k;
    if (style == CAR_ROUND) {
        /* 13 px outside a dial of 289 about a centre 18 px under the picture */
        s.r = 302.0f * k;
        s.cy = 160.0f * k;
        s.a0 = asinf((h - 5.0f * k - s.cy) / s.r);
        s.a1 = asinf((5.0f * k - s.cy) / s.r);
        s.cx = 8.0f * k - s.r * cosf(s.a1);
    } else {
        s.half = 3.0f * k;
        s.x0 = 5.0f * k; s.x1 = w - 5.0f * k;
        s.y = h - 6.5f * k;
    }
    return s;
}

/* The point at u, off pixels outside the bar's middle line. */
static void car_point(const CarShape& s, float u, float off, float* x, float* y) {
    if (s.style == CAR_ROUND) {
        float a = s.a0 + (s.a1 - s.a0) * u;
        *x = s.cx + (s.r + off) * cosf(a);
        *y = s.cy + (s.r + off) * sinf(a);
        if (s.mirror) *x = s.w - *x;
    } else {
        *x = s.x0 + (s.x1 - s.x0) * u;
        *y = s.y + off;
    }
}

/* The other way: u and the distance from the middle line, both in pixels
 * along and across the bar. */
static void car_along(const CarShape& s, float x, float y, float* along, float* across, float* length) {
    if (s.style == CAR_ROUND) {
        if (s.mirror) x = s.w - x;
        float dx = x - s.cx, dy = y - s.cy;
        *across = sqrtf(dx * dx + dy * dy) - s.r;
        *along = (s.a0 - atan2f(dy, dx)) * s.r;
        *length = (s.a0 - s.a1) * s.r;
    } else {
        *across = y - s.y;
        *along = x - s.x0;
        *length = s.x1 - s.x0;
    }
}

/* ---- pictures ------------------------------------------------------------- */

#define CAR_TRACK 0
#define CAR_MARK 1
static GLuint g_carBar[2] = { 0, 0 };
static int g_carBarKey[5] = { -1, -1, -1, -1, -1 };

/* The bar's two pictures, each the size of the whole one: the track with its
 * outline, and the full bar in white, tinted for the filling and the marks. */
static bool car_bar_render(const CarShape& s, bool day) {
    const int key[5] = { s.style, s.w, s.h, s.mirror, day };
    if (g_carBar[0] && memcmp(key, g_carBarKey, sizeof key) == 0) return true;
    unsigned char* px = (unsigned char*)malloc((size_t)s.w * s.h * 4);
    if (!px) return false;
    for (int layer = 0; layer < 2; ++layer) {
        for (int y = 0; y < s.h; ++y) {
            for (int x = 0; x < s.w; ++x) {
                float along, across, len;
                car_along(s, x + 0.5f, y + 0.5f, &along, &across, &len);
                float d = fabsf(across) - s.half;
                float end = along < 0.0f ? -along : along - len;
                float e = d > end ? d : end;             /* past the bar's edge, negative inside */
                float in = badge_clamp01(0.5f - e);
                float r, g, b, a;
                if (layer == CAR_TRACK) {
                    /* a soft outline so the bar reads on any map, and a faint filling */
                    float o = badge_clamp01(1.0f - e / 3.0f) * (e > -0.5f ? 1.0f : 0.0f);
                    float oa = (1.0f - in) * o * (day ? 0.75f : 0.6f), ia = in * (day ? 0.38f : 0.42f);
                    float ic = day ? 0.32f : 0.62f, oc = day ? 1.0f : 0.05f;
                    a = ia + oa;
                    r = g = b = a > 0.0f ? (ic * ia + oc * oa) / a : 0.0f;
                } else {
                    r = g = b = 1.0f;
                    a = badge_clamp01(0.5f - d);
                }
                unsigned char* p = px + ((size_t)y * s.w + x) * 4;
                p[0] = (unsigned char)(r * 255.0f + 0.5f); p[1] = (unsigned char)(g * 255.0f + 0.5f);
                p[2] = (unsigned char)(b * 255.0f + 0.5f); p[3] = (unsigned char)(a * 255.0f + 0.5f);
            }
        }
        if (g_carBar[layer]) glDeleteTextures(1, &g_carBar[layer]);
        g_carBar[layer] = splash_texture(s.w, s.h, px);
    }
    free(px);
    memcpy(g_carBarKey, key, sizeof key);
    return g_carBar[0] && g_carBar[1];
}

/* One value and its unit, on its own shadow or glow, CAR_PAD px all round. */
#define CAR_PAD 6
struct CarText { GLuint tex; int w, h; float width; char key[48]; };
static CarText g_carText[3];

static void car_blur(float* p, float* tmp, int w, int h, int r) {
    for (int pass = 0; pass < 2; ++pass) {       /* across, then down */
        const int n = pass ? h : w, m = pass ? w : h, step = pass ? w : 1, line = pass ? 1 : w;
        for (int j = 0; j < m; ++j) {
            float sum = 0.0f;
            float* q = p + (size_t)j * line;
            for (int i = 0; i < r && i < n; ++i) sum += q[(size_t)i * step];
            for (int i = 0; i < n; ++i) {
                if (i + r < n) sum += q[(size_t)(i + r) * step];
                if (i - r - 1 >= 0) sum -= q[(size_t)(i - r - 1) * step];
                tmp[i] = sum / (2 * r + 1);
            }
            for (int i = 0; i < n; ++i) q[(size_t)i * step] = tmp[i];
        }
    }
}

/* An icon's drawn part in its box, glyph pixels: left, top, width, height. */
static bool car_icon_ink(unsigned cp, const RouteGlyph** icon, int* ink) {
    for (size_t i = 0; i < sizeof(kRouteIcons) / sizeof(kRouteIcons[0]); ++i) {
        const RouteGlyph& g = kRouteIcons[i];
        if (g.cp != cp) continue;
        int x0 = g.w, y0 = g.h, x1 = -1, y1 = -1;
        for (int y = 0; y < g.h; ++y) for (int x = 0; x < g.w; ++x) {
            if (kRouteGlyphData[g.off + y * g.w + x] < 128) continue;
            if (x < x0) x0 = x;
            if (x > x1) x1 = x;
            if (y < y0) y0 = y;
            if (y > y1) y1 = y;
        }
        ink[0] = x0; ink[1] = y0; ink[2] = x1 - x0 + 1; ink[3] = y1 - y0 + 1;
        *icon = &g;
        return x1 >= 0;
    }
    return false;
}

/* A unit, base its line; "l/100" and its like and "l/h" as a fraction: the l small
 * and high, a slash, the 100 or h small and low. Returns its width; ink NULL: only that. */
static float car_unit(float* ink, int w, int h, const char* unit, float x, float base, float px, float upx) {
    const char* slash = strstr(unit, "/100");
    if (!slash) slash = strstr(unit, "/h");
    if (!slash) {
        if (ink) route_text(ink, w, h, unit, x, base, upx, true);
        return route_text_width(unit, upx, true);
    }
    char over[8];
    snprintf(over, sizeof over, "%.*s", (int)(slash - unit), unit);
    const float small = px * 0.60f < 9.0f ? 9.0f : px * 0.60f, bar = px * 0.95f;
    const float ow = route_text_width(over, small, true), sw = route_text_width("/", bar, true);
    const float gap = px * 0.05f;                       /* a thin l is not to look like the slash */
    const float under = ow + gap + sw * 0.76f;          /* the 100 reaches under the slash */
    if (ink) {
        route_text(ink, w, h, over, x, base - px * 0.71f + small * 0.71f, small, true);
        route_text(ink, w, h, "/", x + ow + gap - sw * 0.06f, base, bar, true);
        route_text(ink, w, h, slash + 1, x + under, base, small, true);
    }
    return under + route_text_width(slash + 1, small, true);
}

/* One value; with an icon before it, tall pixels high, its foot on the line. */
static bool car_text(CarText* t, const char* num, const char* unit, float px, bool day, unsigned icon = 0,
                     float tall = 0.0f) {
    char key[48];
    snprintf(key, sizeof key, "%s|%s|%.1f|%d%x", num, unit, px, day, icon);
    if (t->tex && strcmp(key, t->key) == 0) return true;
    const float upx = px * 0.64f < 10.0f ? 10.0f : px * 0.64f;
    const float nw = route_text_width(num, px, true), uw = car_unit(NULL, 0, 0, unit, 0, 0, px, upx);
    const float gap = unit[0] ? px * 0.16f : 0.0f;
    const RouteGlyph* g = NULL;
    int ink[4];
    if (icon && !car_icon_ink(icon, &g, ink)) return false;
    const float ik = icon ? tall / ink[3] : 0.0f;        /* text pixels per glyph pixel */
    const float lead = icon ? ink[2] * ik + px * 0.24f : 0.0f;
    const int w = (int)ceilf(lead + nw + gap + uw) + 2 * CAR_PAD, h = (int)ceilf(px) + 2 * CAR_PAD;
    const size_t n = (size_t)w * h;
    float* a = (float*)calloc(n * 3 + (w > h ? w : h), sizeof(float));
    unsigned char* out = (unsigned char*)malloc(n * 4);
    if (!a || !out) { free(a); free(out); return false; }
    float *numInk = a, *unitInk = a + n, *glow = a + 2 * n, *tmp = a + 3 * n;
    const float base = CAR_PAD + px * 0.86f;
    if (icon)       /* route_icon() wants the middle of the whole box */
        route_icon(numInk, w, h, CAR_PAD + (g->w / 2.0f - ink[0]) * ik, base + (g->h / 2.0f - ink[1] - ink[3]) * ik,
                   ROUTE_ICON_SIZE * ik, icon);
    route_text(numInk, w, h, num, CAR_PAD + lead, base, px, true);
    car_unit(unitInk, w, h, unit, CAR_PAD + lead + nw + gap, base, px, upx);
    for (size_t i = 0; i < n; ++i) glow[i] = numInk[i] > unitInk[i] ? numInk[i] : unitInk[i];
    car_blur(glow, tmp, w, h, 2);
    car_blur(glow, tmp, w, h, 1);
    /* number, unit, and what lies around them */
    float ir, ig, ib, ur, ug, ub;
    badge_rgb(day ? 0x1C2026u : 0xFFFFFFu, &ir, &ig, &ib);
    badge_rgb(day ? 0x3C424Bu : 0xC9CFD7u, &ur, &ug, &ub);
    const float gc = day ? 1.0f : 0.0f;
    for (size_t i = 0; i < n; ++i) {
        float k = badge_clamp01(numInk[i]), u = badge_clamp01(unitInk[i]) * (1.0f - k);
        float s = badge_clamp01(glow[i] * 2.4f) * (day ? 0.85f : 0.78f) * (1.0f - k - u);
        float al = k + u + s;
        unsigned char* p = out + i * 4;
        p[0] = al > 0.0f ? (unsigned char)((ir * k + ur * u + gc * s) / al * 255.0f + 0.5f) : 0;
        p[1] = al > 0.0f ? (unsigned char)((ig * k + ug * u + gc * s) / al * 255.0f + 0.5f) : 0;
        p[2] = al > 0.0f ? (unsigned char)((ib * k + ub * u + gc * s) / al * 255.0f + 0.5f) : 0;
        p[3] = (unsigned char)(badge_clamp01(al) * 255.0f + 0.5f);
    }
    if (t->tex) glDeleteTextures(1, &t->tex);
    t->tex = splash_texture(w, h, out);
    t->w = w; t->h = h; t->width = lead + nw + gap + uw;
    snprintf(t->key, sizeof t->key, "%s", key);
    free(a);
    free(out);
    return t->tex != 0;
}

/* ---- inputs --------------------------------------------------------------- */

static void car_read_place() {
    FILE* f = fopen(CAR_PLACE, "r");
    if (!f) {
        if (g_carLive) LOG("car data: placed by the settings again (%s gone)", CAR_PLACE);
        g_carLive = false;
        return;
    }
    int g[4], size = 0;
    int got = fscanf(f, "%d %d %d %d %d", &g[0], &g[1], &g[2], &g[3], &size);
    fclose(f);
    if (got != 5 || (size != 0 && (size < CAR_MIN || size > CAR_MAX))) return;
    for (int i = 0; i < 4; ++i)
        if (g[i] < -1 || g[i] > 1920) return;
    if (!g_carLive) LOG("car data: placed from the green menu (%s)", CAR_PLACE);
    g_carLive = true;
    memcpy(g_carLiveGap, g, sizeof g);
    g_carLiveSize = size;
}

static void car_read(uint64_t nowUs) {
    if (g_carSlowUs == 0 || nowUs - g_carSlowUs >= CAR_SLOW_US) {
        g_carSlowUs = nowUs;
        car_read_place();
        g_carMoving = access(CAR_MOVE, F_OK) == 0;
    }
    if (g_carReadUs != 0 && nowUs - g_carReadUs < CAR_READ_US) return;
    g_carReadUs = nowUs;
    bool had = g_carHave;
    struct stat st;
    if (stat(CAR_STATE, &st) != 0 || (long)(time(NULL) - st.st_mtime) > CAR_STALE_S) {
        if (had) LOG("car data: hidden, nothing from the car (%s gone or old)", CAR_STATE);
        g_carHave = false;
        g_car = kCarNothing;
        return;
    }
    FILE* f = fopen(CAR_STATE, "r");
    if (!f) return;
    int first = 0, last = -1;
    CarValues v;
    int got = fscanf(f, "%d %d %d %d %d %d %d %d", &first, &v.kind, &v.value, &v.full, &v.fuel, &v.fuelUnit,
                     &v.altitude, &last);
    fclose(f);
    if (got != 8 || first != last || v.kind < 0 || v.kind > CAR_ABOUT) return;   /* half written: keep the last */
    if (!had || (v.kind != g_car.kind && (v.kind < CAR_NOW || g_car.kind < CAR_NOW)) || (v.fuel == CAR_NONE) != (g_car.fuel == CAR_NONE) ||
        (v.altitude == CAR_NONE) != (g_car.altitude == CAR_NONE))
        LOG("car data: bar kind %d (%d of %d), average consumption %d/10 unit %d, altitude %d m (%d = not sent)",
            v.kind, v.value, v.full, v.fuel, v.fuelUnit, v.altitude, CAR_NONE);
    g_car = v;
    g_carHave = true;
}

/* ---- settings -------------------------------------------------------------- */

/* One CLUSTERMAP_CAR_DATA* line; false for any other. */
static bool car_conf_key(const char* key, const char* val) {
    int v = atoi(val);
    if (strncmp(key, "CLUSTERMAP_CAR_DATA", 19) != 0) return false;
    if (strcmp(key, "CLUSTERMAP_CAR_DATA") == 0) g_carOn = v == 1;
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_STYLE") == 0) { if (v >= 0 && v <= 2) g_carStyle = v; }
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_SIZE") == 0) { if (v == 0 || (v >= CAR_MIN && v <= CAR_MAX)) g_carSize = v; }
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_LEFT") == 0) { if (v >= -1 && v <= 1920) g_carLeft = v; }
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_RIGHT") == 0) { if (v >= -1 && v <= 1920) g_carRight = v; }
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_TOP") == 0) { if (v >= -1 && v <= 1080) g_carTop = v; }
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_BOTTOM") == 0) { if (v >= -1 && v <= 1080) g_carBottom = v; }
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_BAR") == 0) g_carNoBar = strcmp(val, "off") == 0;   /* the rest is the jar's */
    else if (strcmp(key, "CLUSTERMAP_CAR_DATA_LOG") != 0) return false;   /* the jar's */
    return true;
}

/* As route_conf_reload(): the badge's look at the installed file says when. */
static void car_conf_reload(bool changed) {
    static bool s_due = false;
    if (changed) s_due = true;
    if (!s_due) return;
    FILE* f = fopen(BADGE_CONF_FILE, "r");
    if (!f) return;
    s_due = false;
    bool was = g_carOn;
    int style = g_carStyle;
    g_carOn = g_carNoBar = false; g_carStyle = 0; g_carSize = 0;
    g_carLeft = g_carRight = g_carTop = g_carBottom = -1;
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        char* p = line;
        while (*p == ' ' || *p == '\t') p++;
        if (*p == '#') continue;
        char* eq = strchr(p, '=');
        if (!eq) continue;
        *eq = '\0';
        char* val = eq + 1;
        while (*val == ' ' || *val == '\t') val++;
        char* end = val + strlen(val) - 1;
        while (end >= val && (*end == '\r' || *end == '\n' || *end == ' ' || *end == '\t')) *end-- = '\0';
        car_conf_key(p, val);
    }
    fclose(f);
    g_carWhere[0] = -1;
    if (g_carOn != was || g_carStyle != style) g_carShownUs = 0;   /* shown anew, with its run-up */
    if (was || g_carOn) LOG("car data: settings read again: %s, style %d", g_carOn ? "on" : "off", g_carStyle);
}

/* ---- the render loop ------------------------------------------------------- */

/* The part of the bar from u0 to u1, out of one of its pictures. */
#define CAR_STEPS 24
static void car_strip(const CarShape& s, int x, int y, int winW, int winH, float u0, float u1, GLuint tex,
                      float r, float g, float b, float a) {
    if (u1 <= u0) return;
    GLfloat pos[(CAR_STEPS + 1) * 4], uv[(CAR_STEPS + 1) * 4];
    int steps = (int)ceilf((u1 - u0) * CAR_STEPS);
    if (steps < 1) steps = 1;
    if (steps > CAR_STEPS) steps = CAR_STEPS;
    for (int i = 0; i <= steps; ++i) {
        for (int side = 0; side < 2; ++side) {
            float px, py;
            car_point(s, u0 + (u1 - u0) * i / steps, side ? s.half + 1.5f : -s.half - 1.5f, &px, &py);
            GLfloat *p = pos + (i * 2 + side) * 2, *q = uv + (i * 2 + side) * 2;
            p[0] = (x + px) / winW * 2.0f - 1.0f;
            p[1] = 1.0f - (y + py) / winH * 2.0f;
            q[0] = px / s.w;
            q[1] = py / s.h;
        }
    }
    glBindTexture(GL_TEXTURE_2D, tex);
    glUniform4f(g_splashTintLoc, r, g, b, a);
    glVertexAttribPointer(g_splashPos, 2, GL_FLOAT, GL_FALSE, 0, pos);
    glVertexAttribPointer(g_splashUv, 2, GL_FLOAT, GL_FALSE, 0, uv);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, (steps + 1) * 2);
}

/* Green, yellow and red, for the night and darker for the day. */
static const float kRamp[2][3][3] = {
    { { 0.18f, 0.85f, 0.42f }, { 1.00f, 0.82f, 0.10f }, { 1.00f, 0.23f, 0.16f } },
    { { 0.02f, 0.62f, 0.28f }, { 0.94f, 0.68f, 0.00f }, { 0.86f, 0.10f, 0.08f } } };

/* The bar filled up to level: green to lo, yellow half way to hi, red from there. */
static void car_fill(const CarShape& s, int x, int y, int winW, int winH, float level, float lo, float hi, bool day) {
    const float (*c)[3] = kRamp[day];
    const float len = s.style == CAR_ROUND ? (s.a0 - s.a1) * s.r : s.x1 - s.x0;
    int n = (int)((hi - lo) * len / 2.0f);               /* a colour for every 2 px */
    n = n < 8 ? 8 : n > 60 ? 60 : n;
    car_strip(s, x, y, winW, winH, 0.0f, level < lo ? level : lo, g_carBar[CAR_MARK], c[0][0], c[0][1], c[0][2], 1);
    for (int i = 0; i < n; ++i) {
        const float u0 = lo + (hi - lo) * i / n, u1 = lo + (hi - lo) * (i + 1) / n;
        if (u0 >= level) return;
        float t = (i + 0.5f) / n * 2.0f;
        const float (*p)[3] = t < 1.0f ? c : c + 1;
        if (t >= 1.0f) t -= 1.0f;
        car_strip(s, x, y, winW, winH, u0, level < u1 ? level : u1, g_carBar[CAR_MARK], p[0][0] + (p[1][0] - p[0][0]) * t,
                  p[0][1] + (p[1][1] - p[0][1]) * t, p[0][2] + (p[1][2] - p[0][2]) * t, 1);
    }
    car_strip(s, x, y, winW, winH, hi, level, g_carBar[CAR_MARK], c[2][0], c[2][1], c[2][2], 1);
}

/* mpg and km/l, the more the better: all of it in the colour of its level, red
 * to 15 l/100 km, yellow at 10, green from 5. Coloured along its length it
 * would stay red at the bottom however well one drives. */
static void car_fill_far(const CarShape& s, int x, int y, int winW, int winH, float level, float per, float end, bool day) {
    const float at = level * end, red = per / 15.0f, yellow = per / 10.0f, green = per / 5.0f;
    float t = at < yellow ? 2.0f - (at - red) / (yellow - red) : 1.0f - (at - yellow) / (green - yellow);
    t = t < 0.0f ? 0.0f : t > 2.0f ? 2.0f : t;
    const float (*c)[3] = kRamp[day] + (t < 1.0f ? 0 : 1);
    if (t >= 1.0f) t -= 1.0f;
    car_strip(s, x, y, winW, winH, 0.0f, level, g_carBar[CAR_MARK], c[0][0] + (c[1][0] - c[0][0]) * t,
              c[0][1] + (c[1][1] - c[0][1]) * t, c[0][2] + (c[1][2] - c[0][2]) * t, 1);
}

/* Text t with its left end (or right end, for the mirrored picture) at x and
 * its baseline's row at y, in window pixels. */
static void car_text_draw(const CarText& t, float x, float y, bool toLeft, int winW, int winH, float a) {
    float x0 = floorf(toLeft ? x - t.width : x) - CAR_PAD, y0 = floorf(y) - CAR_PAD;
    splash_quad(x0, y0, x0 + t.w, y0 + t.h, winW, winH, t.tex, 1, 1, 1, a);
}

static const char* car_fuel_unit(int u) {
    switch (u) {                              /* org.dsi.ifc.global.CarConstants CONSUMPTIONUNIT_* */
    case 0: return "l/100";
    case 1: return "km/l";
    case 2: return "l/h";
    case 3: case 4: case 25: return "mpg";
    case 6: return "kg/100";
    case 7: return "km/kg";
    case 18: return "kWh/100";
    case 19: return "km/kWh";
    default: return "";
    }
}

/* A unit that says how far, not how much: 100 km/l or its miles a gallon at 1 l/100 km. 0 = how much. */
static float car_far(int unit) {
    return unit == 1 ? 100.0f : unit == 3 ? 282.481f : unit == 4 || unit == 25 ? 235.215f : 0.0f;
}
/* Its bar's end, about 4.7 l/100 km, and a line at every ... */
static float car_far_end(int unit) { return unit == 1 ? 20.0f : unit == 3 ? 60.0f : 50.0f; }
static float car_far_line(int unit) { return unit == 1 ? 5.0f : 10.0f; }

/* l/100 km in tenths in such a unit, 99 at most: rolling without fuel. */
static float car_far_value(int tenths, int unit) {
    const float per = car_far(unit), v = tenths / 10.0f;
    return v < per / 99.0f ? 99.0f : per / v;
}

/* l/100 km in tenths, as text in the unit the average has (above); an estimate
 * with "~", from 10 on in whole ones: it is no better, and it has to fit. */
static void car_now_text(char* out, size_t n, int tenths, int unit, bool about = false) {
    const float v = car_far(unit) > 0.0f ? car_far_value(tenths, unit) : tenths / 10.0f;
    const bool whole = about ? v >= 9.95f : car_far(unit) > 0.0f && v >= 99.0f;
    snprintf(out, n, "%s%.*f", about ? "~" : "", whole ? 0 : 1, v);
}

/* After the video, before the swap. */
static void car_draw(int winW, int winH, uint64_t nowUs) {
    if (!g_carOn || g_carFailed || splash_active()) return;
    car_read(nowUs);

    /* Style and place: the knob's, the settings', the window's own. */
    int style = g_carStyle ? g_carStyle : CAR_FLAT;
    const CarPlace* own = NULL;
    for (size_t i = 0; i < sizeof(kCarPlaces) / sizeof(kCarPlaces[0]); ++i)
        if (kCarPlaces[i].winW == winW && kCarPlaces[i].winH == winH) own = &kCarPlaces[i];
    if (own && !g_carStyle) style = own->style;
    int size = own ? own->size[style - 1] : style == CAR_ROUND ? winH * 45 / 100 : winH / 10;
    int setSize = g_carLive ? g_carLiveSize : g_carSize;
    if (setSize > 0) size = setSize;
    if (size > CAR_MAX) size = CAR_MAX;
    if (size > winH * 2 / 3) size = winH * 2 / 3;
    if (size < CAR_MIN) size = CAR_MIN;
    if (CAR_WIDTH(style, size) > winW) size = style == CAR_ROUND ? winW : winW / 6;
    const int w = CAR_WIDTH(style, size), h = size;
    if (size < CAR_MIN || h > winH) return;
    int gL = g_carLeft, gR = g_carRight, gT = g_carTop, gB = g_carBottom;
    if (g_carLive) { gL = g_carLiveGap[0]; gR = g_carLiveGap[1]; gT = g_carLiveGap[2]; gB = g_carLiveGap[3]; }
    int x = gL >= 0 ? gL : gR >= 0 ? winW - gR - w : own ? own->left[style - 1] : style == CAR_ROUND ? 8 : (winW - w) / 2;
    int y = gT >= 0 ? gT : gB >= 0 ? winH - gB - h : own ? own->top[style - 1]
          : style == CAR_ROUND ? (winH - h) / 2 : winH - h - winH / 12;
    if (x > winW - w) x = winW - w;
    if (x < 0) x = 0;
    if (y > winH - h) y = winH - h;
    if (y < 0) y = 0;
    /* Written even while hidden, so the green menu can place it at a standstill. */
    const int where[7] = { winW, winH, x, y, w, h, style };
    if (memcmp(where, g_carWhere, sizeof where) != 0) {
        memcpy(g_carWhere, where, sizeof where);
        LOG("car data: %s, %dx%d px, %d from the left and %d from the top of a %dx%d window",
            style == CAR_ROUND ? "round" : "horizontal", w, h, x, y, winW, winH);
        FILE* f = fopen(CAR_WHERE, "w");
        if (f) {
            fprintf(f, "%d %d %d %d %d %d %d\n", winW, winH, x, y, w, h, style);
            fclose(f);
        }
    }
    if (!g_carHave && !g_carMoving) { g_carShownUs = 0; return; }

    CarValues v = g_car;
    const bool hour = v.kind == CAR_HOUR;             /* only the number: the bar is for l/100 km */
    const bool about = v.kind == CAR_ABOUT;           /* "~" before the number */
    const int used = v.value;
    if (about) v.kind = CAR_NOW;
    if (hour) { v.kind = CAR_NOW; v.value = CAR_NONE; }
    if (g_carMoving) {
        if (!hour && (v.kind == 0 || v.value == CAR_NONE)) { v.kind = kCarSample.kind; v.value = kCarSample.value; v.full = kCarSample.full; }
        if (v.fuel == CAR_NONE) { v.fuel = kCarSample.fuel; v.fuelUnit = 0; }
        if (v.altitude == CAR_NONE) v.altitude = kCarSample.altitude;
    }
    if (g_carNoBar) { v.kind = 0; v.value = CAR_NONE; }
    if (g_carShownUs == 0) {
        g_carShownUs = nowUs;
        g_carAt = g_carGoal = g_carPeak = 0.0f;
        g_carEndKind = -1;
        g_carFrameUs = g_carGoalUs = nowUs;
        g_carSampledUs = 0;
        g_carNumberUs = 0;
        LOG("car data: shown");
    }
    const uint64_t shownFor = nowUs - g_carShownUs;
    const bool waiting = shownFor < CAR_WAIT_US;      /* a value may still come */
    const bool withBar = !g_carNoBar && (v.kind != 0 || waiting), withFuel = v.fuel != CAR_NONE || waiting;
    const bool withAlt = v.altitude != CAR_NONE || waiting;
    if (!withBar && !withFuel && !withAlt) return;

    if (g_carSampledUs == 0 || nowUs - g_carSampledUs >= CAR_SAMPLE_US) {
        g_carSampledUs = nowUs;
        int luma = badge_map_luma(winW, winH, x, y, w, h);
        bool day = luma < 0 ? g_carDay : g_carDay ? luma > BADGE_DARK_LUMA : luma > BADGE_LIGHT_LUMA;
        if (day != g_carDay) LOG("car data: %s look (map brightness %d)", day ? "day" : "night", luma);
        g_carDay = day;
    }

    /* The bar glides to the last value, at a pace that fits how often values
     * come: about a third of the time between two of them. */
    const float far = v.kind == CAR_NOW ? car_far(v.fuelUnit) : 0.0f;       /* mpg, km/l: its bar is for that */
    const bool miles = v.fuelUnit == 3 || v.fuelUnit == 4 || v.fuelUnit == 25;
    const float full = far > 0.0f ? car_far_end(v.fuelUnit) * 10.0f
                     : v.kind && v.full > 0 ? (float)v.full : g_carEnd > 0.0f ? g_carEnd : 1.0f;
    const float want = far > 0.0f && v.value != CAR_NONE ? car_far_value(v.value, v.fuelUnit) * 10.0f : v.kind ? (float)v.value : 0.0f;
    const float goal = want > 0.0f ? (want < full ? want : full) : 0.0f;
    if (fabsf(goal - g_carGoal) > 0.001f * full) {
        float every = (nowUs - g_carGoalUs) / 1000000.0f;
        float glide = every * 0.35f;
        g_carGlide = glide < 0.08f ? 0.08f : glide > 0.40f ? 0.40f : glide;
        g_carGoal = goal;
        g_carGoalUs = nowUs;
    }
    float dt = nowUs > g_carFrameUs ? (nowUs - g_carFrameUs) / 1000000.0f : 0.0f;
    g_carFrameUs = nowUs;
    g_carAt += (g_carGoal - g_carAt) * (1.0f - expf(-dt / g_carGlide));
    /* So does its end, softly at both ends of the way, in about a second. */
    if (v.kind != g_carEndKind) {
        g_carEndKind = v.kind;
        g_carEnd = g_carEndMid = full;
    }
    const float step = 1.0f - expf(-dt / CAR_END_S);
    g_carEndMid += (full - g_carEndMid) * step;
    g_carEnd += (g_carEndMid - g_carEnd) * step;
    if (fabsf(full - g_carEnd) < 0.001f * full && fabsf(full - g_carEndMid) < 0.001f * full) g_carEnd = g_carEndMid = full;
    const float at = badge_clamp01(g_carAt / g_carEnd);
    float level = at;
    if (shownFor < CAR_SWEEP_US)                       /* up and back once, like a needle */
        level = sinf(3.14159265f * shownFor / (float)CAR_SWEEP_US);
    else if (at > g_carPeak || nowUs - g_carPeakUs > CAR_PEAK_US) {
        g_carPeak = at;
        g_carPeakUs = nowUs;
    }
    if (v.kind == CAR_NOW ? used != CAR_NONE || v.value != CAR_NONE : goal >= 0.15f * full) g_carNumberUs = nowUs;
    const bool number = v.kind != 0 && g_carNumberUs != 0 && nowUs - g_carNumberUs < CAR_NUMBER_US;

    const bool mirror = style == CAR_ROUND && x + w / 2 > winW / 2;
    const CarShape s = car_shape(style, w, h, mirror);
    const float px = style == CAR_ROUND ? h * 15.0f / 142.0f : h * 15.0f / 36.0f;
    char fuel[24] = "\xC3\x98 --", alt[16] = "--";
    static char bar[16];                               /* the last number and its unit, while it fades out */
    static const char* barUnit = "";
    if (v.fuel != CAR_NONE) snprintf(fuel, sizeof fuel, "\xC3\x98 %d.%d", v.fuel / 10, abs(v.fuel) % 10);
    if (v.altitude != CAR_NONE) snprintf(alt, sizeof alt, "%d", miles ? (int)floorf(v.altitude * 3.28084f + 0.5f) : v.altitude);
    /* Both consumptions in the same unit, unless the average is of another fuel or of electricity:
     * the one right now is in l/100 km as it comes then. */
    const char* fuelUnit = car_fuel_unit(v.fuelUnit == CAR_NONE ? 0 : v.fuelUnit);
    const char* nowUnit = far > 0.0f ? fuelUnit : car_fuel_unit(0);
    if (v.kind != CAR_NOW) barUnit = v.kind == 1 ? "bar" : v.kind == 2 ? "%" : v.kind == 3 ? "kW" : "Nm";
    if (v.kind == CAR_NOW) {
        if (hour && used != CAR_NONE) {
            const float gallon = v.fuelUnit == 3 ? 4.54609f : 3.78541f;
            snprintf(bar, sizeof bar, "%.1f", miles ? used / 10.0f / gallon : used / 10.0f);
            barUnit = miles ? "gal/h" : "l/h";
        } else if (v.value != CAR_NONE) {
            car_now_text(bar, sizeof bar, v.value, v.fuelUnit, about);
            barUnit = nowUnit;
        }
    } else if (v.kind == 1) {
        int t = (v.value < 0 ? 0 : v.value + 5) / 10;
        snprintf(bar, sizeof bar, "%d.%d", t / 10, t % 10);
    } else {
        snprintf(bar, sizeof bar, "%d", v.value < 0 ? 0 : v.value);
    }
    if (!overlay_program() || (withBar && !car_bar_render(s, g_carDay)) ||
        (withFuel && !car_text(&g_carText[0], fuel, fuelUnit, px, g_carDay)) ||
        (withAlt && !car_text(&g_carText[1], alt, miles ? "ft" : "m", px, g_carDay, ROUTE_ICON_LANDSCAPE, px * 0.60f)) ||
        (number && !car_text(&g_carText[2], bar, barUnit, px, g_carDay,
                             v.kind == CAR_NOW ? ROUTE_ICON_LOCAL_GAS_STATION : 0, px * 0.80f))) {
        LOGE("car data: could not be drawn; off");
        g_carFailed = true;
        return;
    }

    glUseProgram(g_splashProg);
    glActiveTexture(GL_TEXTURE3);
    glUniform1i(g_splashTexLoc, 3);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
    glEnableVertexAttribArray(g_splashPos);
    glEnableVertexAttribArray(g_splashUv);
    if (withBar) {
        splash_quad((float)x, (float)y, (float)(x + w), (float)(y + h), winW, winH, g_carBar[CAR_TRACK], 1, 1, 1, 1);
        const bool fuelNow = v.kind == CAR_NOW;          /* its colours are for 5, 10 and 15 l/100 km */
        if (far > 0.0f) car_fill_far(s, x, y, winW, winH, badge_clamp01(level), far, g_carEnd / 10.0f, g_carDay);
        else car_fill(s, x, y, winW, winH, badge_clamp01(level), fuelNow ? 50.0f / g_carEnd : 0.25f,
                 fuelNow ? 150.0f / g_carEnd : 0.75f, g_carDay);
        /* a thin line at every half bar of boost, every 5 l/100 km, 10 mpg, 5 km/l */
        const int line = far > 0.0f ? (int)(car_far_line(v.fuelUnit) * 10.0f) : 50;
        const float tick = g_carDay ? 1.0f : 0.05f;
        for (int t = line; (v.kind == 1 || v.kind == CAR_NOW) && t < g_carEnd * 0.996f; t += line)
            car_strip(s, x, y, winW, winH, t / g_carEnd - 0.004f, t / g_carEnd + 0.004f, g_carBar[CAR_MARK],
                      tick, tick, tick, 0.8f);
        if (v.kind != CAR_NOW && shownFor >= CAR_SWEEP_US && g_carPeak > 0.15f && g_carPeak > at + 0.03f)
            car_strip(s, x, y, winW, winH, g_carPeak - 0.012f, badge_clamp01(g_carPeak + 0.012f), g_carBar[CAR_MARK],
                      g_carDay ? 0.11f : 1.0f, g_carDay ? 0.13f : 1.0f, g_carDay ? 0.15f : 1.0f, 1);
    }
    const float numberA = !number ? 0.0f : badge_clamp01((CAR_NUMBER_US - (nowUs - g_carNumberUs)) / 400000.0f);
    if (style == CAR_ROUND) {
        /* beside the bar, each on its own row; the number low, clear of them */
        const float k = h / 142.0f;
        const float rows[3] = { 7.0f * k, 28.0f * k, 110.0f * k };
        const bool on[3] = { withFuel, withAlt, number };
        int row = 0;
        for (int i = 0; i < 3; ++i) {
            if (!on[i]) continue;
            float top = i == 2 ? rows[2] : rows[row++], mid = top + px / 2.0f, dy = mid - s.cy;
            float bx = s.cx + sqrtf(s.r * s.r - dy * dy) + s.half + 9.0f * k;   /* left of the row */
            car_text_draw(g_carText[i], x + (mirror ? w - bx : bx), y + top, mirror, winW, winH, i == 2 ? numberA : 1.0f);
        }
    } else {
        const float top = y + 5.0f * h / 36.0f;
        if (number) car_text_draw(g_carText[2], x + s.x0, top, false, winW, winH, numberA);
        if (withFuel) car_text_draw(g_carText[0], x + s.x1, top, true, winW, winH, 1);
        if (withAlt) car_text_draw(g_carText[1], withBar ? x + s.x0 + (s.x1 - s.x0) * 0.345f : x + s.x0,
                                   top, false, winW, winH, 1);
    }
    glDisableVertexAttribArray(g_splashPos);
    glDisableVertexAttribArray(g_splashUv);
    glDisable(GL_BLEND);
    glActiveTexture(GL_TEXTURE0);
}
