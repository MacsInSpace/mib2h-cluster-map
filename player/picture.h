/*
 * The phone's picture light or dark: the one day/night check for everything
 * that follows the phone's look (docs/DayNight.md).
 *
 * The phone picks its own day or night look (Android Auto's setting can
 * force either, whatever the car says), and it never tells the car. The
 * cockpit's map follows the same look as the main screen, so while frames
 * come into memory here the player measures how bright the picture is: the
 * mean luma of a PICTURE_COLS x PICTURE_ROWS grid over all of it, every
 * PICTURE_EVERY_US, before anything is drawn over it. It turns light at
 * PICTURE_LIGHT and dark again at PICTURE_DARK (a margin, so a park or a lake
 * on the map does not flip it). An A6's Google Maps: 60-90 at night, 190-220
 * by day.
 *
 * It runs only while somebody listens. Whoever draws in the player registers
 * once with the feature's switch, PictureListener, and asks picture_day().
 * What runs elsewhere on the unit has its setting in kPictureKeys and reads
 * PICTURE_FILE, "<1 light, 0 dark> <mean luma 0-255>", written at a change and
 * every PICTURE_FILE_US while one of those is on (read when the player starts:
 * at each phone connection). The touchpad cursor (AaTouch) uses it while it is
 * fresh (6 s); without frames in memory (NvSS draws straight to the cockpit,
 * no phone, the map off) the file gets old and the cursor follows the car's
 * design.
 */

#define PICTURE_FILE "/tmp/clustermap-picture.theme"
#define PICTURE_COLS 32
#define PICTURE_ROWS 16
#define PICTURE_EVERY_US 500000ULL
#define PICTURE_FILE_US 2000000ULL
#define PICTURE_LIGHT 130
#define PICTURE_DARK 100

static int g_pictureLight = -1;           /* -1 not measured, 0 dark, 1 light */
static uint64_t g_pictureAtUs = 0, g_pictureFileUs = 0;

/* Somebody who follows the look: a name for the log and the switch that says
 * whether it is on, looked at with every picture. One line in the feature's
 * own file: static PictureListener g_xListener("x", &g_xOn); */
struct PictureListener {
    const char* name;
    const bool* on;
    PictureListener* next;
    PictureListener(const char* n, const bool* o);
};
static PictureListener* g_pictureListeners = NULL;
inline PictureListener::PictureListener(const char* n, const bool* o) : name(n), on(o), next(g_pictureListeners) {
    g_pictureListeners = this;
}

/* The settings of those outside the player, "1" = on: they get the file. */
static const char* const kPictureKeys[] = { "CLUSTERMAP_AA_TOUCH_CURSOR", "CLUSTERMAP_CP_TOUCH_CURSOR" };
static bool g_pictureOn = false;          /* one of them is on: the file */
static PictureListener g_pictureFileListener("the touch cursor's file", &g_pictureOn);

static bool picture_conf_key(const char* key, const char* val) {
    for (size_t i = 0; i < sizeof(kPictureKeys) / sizeof(kPictureKeys[0]); ++i) {
        if (strcmp(key, kPictureKeys[i]) != 0) continue;
        if (strcmp(val, "1") == 0) g_pictureOn = true;
        return true;
    }
    return false;
}

/* The day look; night until the first picture is measured. */
static inline bool picture_day() { return g_pictureLight == 1; }

/* Whether anybody listens; the log says who, when that changes. */
static bool picture_wanted() {
    static unsigned s_who = 0;
    unsigned who = 0, bit = 1;
    for (PictureListener* l = g_pictureListeners; l; l = l->next, bit <<= 1)
        if (*l->on) who |= bit;
    if (who == s_who) return who != 0;
    s_who = who;
    char names[160] = "";
    bit = 1;
    for (PictureListener* l = g_pictureListeners; l; l = l->next, bit <<= 1) {
        size_t n = strlen(names);
        if (who & bit) snprintf(names + n, sizeof names - n, "%s%s", n ? ", " : "", l->name);
    }
    if (who) LOG("picture: day/night check on, for %s", names);
    else LOG("picture: day/night check off, nobody listens");
    return who != 0;
}

/* Each picture, before it is drawn. */
static void picture_note(const uint8_t* y, int w, int h, uint64_t now)
{
    if (!picture_wanted()) {
        g_pictureAtUs = 0;                    /* on again: measured at once, the last look until then */
        return;
    }
    if (!y || w < PICTURE_COLS || h < PICTURE_ROWS)
        return;
    if (g_pictureAtUs && now - g_pictureAtUs < PICTURE_EVERY_US)
        return;
    g_pictureAtUs = now;
    unsigned sum = 0;
    for (int r = 0; r < PICTURE_ROWS; r++) {
        const uint8_t* row = y + (size_t)((2 * r + 1) * h / (2 * PICTURE_ROWS)) * w;
        for (int c = 0; c < PICTURE_COLS; c++)
            sum += row[(2 * c + 1) * w / (2 * PICTURE_COLS)];
    }
    int mean = (int)(sum / (PICTURE_COLS * PICTURE_ROWS));
    int light = g_pictureLight;
    if (light != 1 && mean >= PICTURE_LIGHT)
        light = 1;
    else if (light != 0 && mean <= PICTURE_DARK)
        light = 0;
    else if (light < 0)
        light = mean > (PICTURE_LIGHT + PICTURE_DARK) / 2;
    const bool changed = light != g_pictureLight;
    if (changed) LOG("picture: %s (mean luma %d)", light ? "light" : "dark", mean);
    g_pictureLight = light;
    if (!g_pictureOn || (!changed && g_pictureFileUs && now - g_pictureFileUs < PICTURE_FILE_US))
        return;
    g_pictureFileUs = now;
    FILE* f = fopen(PICTURE_FILE, "w");       /* written in place: /tmp cannot rename on the units */
    if (f) {
        fprintf(f, "%d %d\n", light, mean);
        fclose(f);
    }
}
