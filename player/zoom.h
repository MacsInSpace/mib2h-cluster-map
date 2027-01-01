/*
 * Picture zoom: the steering-wheel roller enlarges the CarPlay picture here,
 * in the player, for map apps that ignore CarPlay's own zoom command (Waze).
 *
 * CLUSTERMAP_CARPLAY_PICTURE_ZOOM=1 (off by default). It is a crop, as when
 * zooming into a photo: no new detail, what is near the edges goes, and it
 * never goes wider than the phone's picture. CLUSTERMAP_CARPLAY_FRAME_SCALE
 * gives it more pixels to enlarge, and a wider picture to zoom out to:
 * CLUSTERMAP_CARPLAY_PICTURE_ZOOM_START=<0-8> is the level it starts at, so
 * the roller can go out from there.
 *
 * CLUSTERMAP_CARPLAY_PICTURE_ZOOM_SPEED=<from>,<to> (km/h): from _START's
 * level at the first speed out to the whole picture at the second, by itself.
 * The speed is the speed badge's (player/badge.h). A roller step moves the
 * level from there and stays as an offset.
 *
 * The roller's steps come from the CarPlay hook (libaltscreen111_gen2.c,
 * gen2_process_wheel_zoom): while ZOOM_MARKER exists it hands each "MZ01"
 * datagram on to ZOOM_PORT instead of asking the iPhone to zoom, so an app
 * that does follow the command isn't zoomed twice. The marker is made only
 * once a picture has been drawn with OpenGL and the port is open: with
 * Audi's hardware decoder drawing straight to the cockpit, or without this
 * setting, the roller keeps working as before.
 *
 * CLUSTERMAP_CARPLAY_PICTURE_ZOOM_CENTER=<x>,<y>: the point that stays put,
 * in percent of the picture from its top left; set it on the car's arrow.
 *
 * CLUSTERMAP_CARPLAY_PICTURE_ZOOM_KEEP=<x>,<y>,<w>,<h>[/<x>,<y>,<w>,<h>...]:
 * parts of the picture (percent) drawn over the zoomed map as they are, for
 * the app's turn and arrival cards. The phone sends one flat picture, so
 * with no card there that part of the map is shown not zoomed.
 */
#define ZOOM_MARKER "/tmp/clustermap-picture-zoom"
#ifndef ZOOM_PORT
#define ZOOM_PORT 19823
#endif
#define ZOOM_MAX_LEVEL 8                  /* 1.1 a step: 2.14 times at the most */

static bool g_zoomOn = false;             /* CLUSTERMAP_CARPLAY_PICTURE_ZOOM */
static int g_zoomX = 50, g_zoomY = 60;    /* _CENTER, percent */
static int g_zoomStart = 0;               /* _START, the level at the first picture */
#define ZOOM_KEEP_MAX 4
static int g_zoomKeep[ZOOM_KEEP_MAX][4];  /* _KEEP: x, y, width, height, percent */
static int g_zoomKeeps = 0;
static int g_zoomLevel = 0;               /* 0 = the whole picture */
static int g_zoomFrom = 0, g_zoomTo = 0;  /* _SPEED, km/h; g_zoomTo 0 = off */
static int g_zoomAuto = 0;                /* the level the speed asks for */
static int g_zoomOffset = 0;              /* what the roller added to it */
static uint64_t g_zoomAutoUs = 0;         /* its last step */
static int g_zoomSock = -1;

/* All areas or none: a line with a bad one is ignored. */
static void zoom_keep_conf(const char* val) {
    int keep[ZOOM_KEEP_MAX][4], n = 0, used = 0;
    for (;;) {
        if (n == ZOOM_KEEP_MAX) return;
        int* k = keep[n];
        if (sscanf(val, "%3d,%3d,%3d,%3d%n", &k[0], &k[1], &k[2], &k[3], &used) != 4 ||
            k[0] < 0 || k[1] < 0 || k[2] < 1 || k[3] < 1 || k[0] + k[2] > 100 || k[1] + k[3] > 100)
            return;
        ++n;
        val += used;
        if (*val == '\0') break;
        if (*val++ != '/') return;
    }
    memcpy(g_zoomKeep, keep, sizeof keep[0] * n);
    g_zoomKeeps = n;
}

static bool zoom_conf_key(const char* key, const char* val) {
    if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM") == 0) {
        g_zoomOn = strcmp(val, "1") == 0;
    } else if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM_CENTER") == 0) {
        int x, y;
        if (sscanf(val, "%d,%d", &x, &y) == 2 && x >= 0 && x <= 100 && y >= 0 && y <= 100) {
            g_zoomX = x;
            g_zoomY = y;
        }
    } else if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM_START") == 0) {
        int l;
        if (sscanf(val, "%d", &l) == 1 && l >= 0 && l <= ZOOM_MAX_LEVEL) g_zoomStart = l;
    } else if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM_SPEED") == 0) {
        int from, to;
        if (sscanf(val, "%d,%d", &from, &to) == 2 && from >= 0 && from < to && to <= 300) {
            g_zoomFrom = from;
            g_zoomTo = to;
        }
    } else if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM_KEEP") == 0) {
        zoom_keep_conf(val);
    } else {
        return false;
    }
    return true;
}

static void zoom_stop() {
    if (g_zoomSock < 0) return;
    unlink(ZOOM_MARKER);
    close(g_zoomSock);
    g_zoomSock = -1;
}

/* After the first drawn picture. Any failure leaves the roller as it was. */
static void zoom_start() {
    if (!g_zoomOn || g_zoomSock >= 0) return;
    struct sockaddr_in a;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    a.sin_port = htons(ZOOM_PORT);
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    if (s >= 0 && bind(s, (struct sockaddr*)&a, sizeof a) == 0 &&
        fcntl(s, F_SETFL, O_NONBLOCK) == 0) {
        fcntl(s, F_SETFD, FD_CLOEXEC);
        int m = open(ZOOM_MARKER, O_CREAT | O_WRONLY | O_TRUNC, 0644);
        if (m >= 0) {
            close(m);
            g_zoomSock = s;
            g_zoomLevel = g_zoomAuto = g_zoomStart;
            g_zoomOffset = 0;
            g_zoomAutoUs = 0;
            LOG("picture zoom: on, the roller enlarges the picture around %d,%d %%, from level %d of %d, %d areas kept",
                g_zoomX, g_zoomY, g_zoomLevel, ZOOM_MAX_LEVEL, g_zoomKeeps);
            if (g_zoomTo > 0)
                LOG("picture zoom: by speed, %d to %d km/h%s", g_zoomFrom, g_zoomTo,
                    g_zoomStart > 0 ? "" : ", but no start level to zoom out from");
            return;
        }
    }
    LOG("picture zoom: not started (errno=%d), the roller asks the phone to zoom", errno);
    if (s >= 0) close(s);
    g_zoomOn = false;
}

/* Takes the waiting roller steps; true when the zoom changed. Positive steps
 * zoom out, as in the stock map's scale list. */
static bool zoom_poll() {
    if (g_zoomSock < 0) return false;
    int before = g_zoomLevel;
    unsigned char b[9];
    ssize_t n;
    for (int left = 16; left > 0 && (n = recv(g_zoomSock, b, sizeof b, 0)) >= 0; --left) {
        if (n != 8 || memcmp(b, "MZ01", 4) != 0) continue;
        uint32_t wire;
        memcpy(&wire, b + 4, 4);
        int steps = (int)(int32_t)ntohl(wire);
        if (steps < -32 || steps > 32) continue;
        g_zoomLevel -= steps;
        if (g_zoomLevel < 0) g_zoomLevel = 0;
        if (g_zoomLevel > ZOOM_MAX_LEVEL) g_zoomLevel = ZOOM_MAX_LEVEL;
    }
    if (g_zoomLevel == before) return false;
    g_zoomOffset = g_zoomLevel - g_zoomAuto;
    LOG("picture zoom: level %d of %d", g_zoomLevel, ZOOM_MAX_LEVEL);
    return true;
}

static bool zoom_by_speed() { return g_zoomSock >= 0 && g_zoomTo > 0 && g_zoomStart > 0; }

/* The car's speed now; true when the zoom changed. One level a second at the
 * most, and only once the speed is clearly past the middle between two
 * levels, so that a steady speed there doesn't flip it. */
static bool zoom_speed(int kmh, uint64_t nowUs) {
    if (!zoom_by_speed() || kmh < 0) return false;
    float want = (float)g_zoomStart * (float)(g_zoomTo - kmh) / (float)(g_zoomTo - g_zoomFrom);
    if (want < 0.0f) want = 0.0f;
    if (want > (float)g_zoomStart) want = (float)g_zoomStart;
    if (fabsf(want - (float)g_zoomAuto) < 0.7f) return false;
    if (g_zoomAutoUs != 0 && nowUs - g_zoomAutoUs < 1000000ULL) return false;
    g_zoomAutoUs = nowUs;
    g_zoomAuto += want < (float)g_zoomAuto ? -1 : 1;
    int level = g_zoomAuto + g_zoomOffset;
    if (level < 0) level = 0;
    if (level > ZOOM_MAX_LEVEL) level = ZOOM_MAX_LEVEL;
    if (level == g_zoomLevel) return false;
    g_zoomLevel = level;
    static int s_logged = 0;              /* a long drive has many */
    if (s_logged++ < 50) LOG("picture zoom: level %d of %d at %d km/h", level, ZOOM_MAX_LEVEL, kmh);
    return true;
}

/* in: the picture's four texture corners (fit_frame: top left, top right,
 * bottom right, bottom left). out: the part of it to draw. */
static void zoom_coords(const float in[8], float out[8]) {
    float scale = 1.0f;
    for (int i = 0; i < g_zoomLevel; ++i) scale /= 1.1f;
    float cx = in[0] + (in[4] - in[0]) * (float)g_zoomX / 100.0f;
    float cy = in[1] + (in[5] - in[1]) * (float)g_zoomY / 100.0f;
    for (int i = 0; i < 8; i += 2) {
        out[i] = cx + (in[i] - cx) * scale;
        out[i + 1] = cy + (in[i + 1] - cy) * scale;
    }
}

/* The kept areas to draw over the zoomed picture. */
static int zoom_keeps() { return g_zoomLevel > 0 ? g_zoomKeeps : 0; }

/* Area i as a triangle fan with rounded corners, like the cards, so that no
 * square of unzoomed map shows around one: its points in the window (v, x y z)
 * and in the texture (t), from the whole picture's. A low area, such as the
 * arrival bar, gets round ends. winW, winH: the window in pixels. */
#define ZOOM_KEEP_ARC 7                       /* points in a corner */
#define ZOOM_KEEP_POINTS (4 * ZOOM_KEEP_ARC)
#define ZOOM_KEEP_RADIUS 0.04f                /* of the picture's height */
static void zoom_keep_coords(int i, const float vin[12], const float tin[8], int winW, int winH,
                             float v[ZOOM_KEEP_POINTS * 3], float t[ZOOM_KEEP_POINTS * 2]) {
    const int* k = g_zoomKeep[i];
    float x0 = (float)k[0] / 100.0f, w = (float)k[2] / 100.0f;
    float y0 = (float)k[1] / 100.0f, h = (float)k[3] / 100.0f;
    float aspect = fabsf((vin[6] - vin[0]) * (float)winW) / fabsf((vin[7] - vin[1]) * (float)winH);
    float ry = ZOOM_KEEP_RADIUS;
    if (ry > h / 2) ry = h / 2;
    if (ry > w * aspect / 2) ry = w * aspect / 2;
    float rx = ry / aspect;
    for (int p = 0; p < ZOOM_KEEP_POINTS; ++p) {
        int c = p / ZOOM_KEEP_ARC;            /* top left, top right, bottom right, bottom left */
        float a = 1.5707963f * ((float)(c + 2) + (float)(p % ZOOM_KEEP_ARC) / (float)(ZOOM_KEEP_ARC - 1));
        float x = (c == 1 || c == 2 ? x0 + w - rx : x0 + rx) + rx * cosf(a);
        float y = (c >= 2 ? y0 + h - ry : y0 + ry) + ry * sinf(a);
        v[p * 3] = vin[0] + (vin[6] - vin[0]) * x;
        v[p * 3 + 1] = vin[1] + (vin[7] - vin[1]) * y;
        v[p * 3 + 2] = 0.0f;
        t[p * 2] = tin[0] + (tin[4] - tin[0]) * x;
        t[p * 2 + 1] = tin[1] + (tin[5] - tin[1]) * y;
    }
}
