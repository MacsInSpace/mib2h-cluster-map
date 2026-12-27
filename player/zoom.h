/*
 * Picture zoom: the steering-wheel roller enlarges the CarPlay picture here,
 * in the player, for map apps that ignore CarPlay's own zoom command (Waze).
 *
 * CLUSTERMAP_CARPLAY_PICTURE_ZOOM=1 (off by default). It is a crop, as when
 * zooming into a photo: no new detail, what is near the edges goes, and it
 * never goes wider than the phone's picture. CLUSTERMAP_CARPLAY_FRAME_SCALE
 * gives it more pixels to enlarge.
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
 */
#define ZOOM_MARKER "/tmp/clustermap-picture-zoom"
#ifndef ZOOM_PORT
#define ZOOM_PORT 19823
#endif
#define ZOOM_MAX_LEVEL 8                  /* 1.1 a step: 2.14 times at the most */

static bool g_zoomOn = false;             /* CLUSTERMAP_CARPLAY_PICTURE_ZOOM */
static int g_zoomX = 50, g_zoomY = 60;    /* _CENTER, percent */
static int g_zoomLevel = 0;               /* 0 = the whole picture */
static int g_zoomSock = -1;

static bool zoom_conf_key(const char* key, const char* val) {
    if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM") == 0) {
        g_zoomOn = strcmp(val, "1") == 0;
    } else if (strcmp(key, "CLUSTERMAP_CARPLAY_PICTURE_ZOOM_CENTER") == 0) {
        int x, y;
        if (sscanf(val, "%d,%d", &x, &y) == 2 && x >= 0 && x <= 100 && y >= 0 && y <= 100) {
            g_zoomX = x;
            g_zoomY = y;
        }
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
            LOG("picture zoom: on, the roller enlarges the picture around %d,%d %%", g_zoomX, g_zoomY);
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
    LOG("picture zoom: level %d of %d", g_zoomLevel, ZOOM_MAX_LEVEL);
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
