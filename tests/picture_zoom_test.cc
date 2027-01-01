/*
 * The player's picture zoom (player/zoom.h) on a host: off as shipped; on, the
 * roller's "MZ01" datagrams (as the CarPlay hook hands them on) change the
 * level between 0 and ZOOM_MAX_LEVEL, anything else is ignored; what is drawn
 * stays inside the picture and the set point stays put; the marker file the
 * hook looks for is there only while the port is open.
 *
 * It makes /tmp/clustermap-picture-zoom (the path the hook reads) and removes it.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <netinet/in.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define LOG(...) (printf("      log: " __VA_ARGS__), printf("\n"))
#include "../player/zoom.h"

static int fails;
static void check(const char* what, bool ok) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) fails++;
}

static void sendRaw(const void* p, size_t n) {
    struct sockaddr_in a;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    a.sin_port = htons(ZOOM_PORT);
    int s = socket(AF_INET, SOCK_DGRAM, 0);
    sendto(s, p, n, 0, (struct sockaddr*)&a, sizeof a);
    close(s);
    usleep(20000);
}
static void roll(int steps) {
    unsigned char b[8] = {'M', 'Z', '0', '1'};
    uint32_t w = htonl((uint32_t)steps);
    memcpy(b + 4, &w, 4);
    sendRaw(b, 8);
}
static bool marker() { return access(ZOOM_MARKER, F_OK) == 0; }

int main() {
    const float whole[8] = {0, 0, 1, 0, 1, 1, 0, 1};
    const float margins[8] = {0.1f, 0.2f, 0.9f, 0.2f, 0.9f, 0.8f, 0.1f, 0.8f};
    float t[8];
    unlink(ZOOM_MARKER);

    zoom_start();
    check("off as shipped: no port, no marker", g_zoomSock < 0 && !marker());
    zoom_coords(whole, t);
    check("off: the whole picture", memcmp(t, whole, sizeof t) == 0);

    check("other keys left alone", !zoom_conf_key("CLUSTERMAP_CARPLAY_ZOOM", "1") && !g_zoomOn);
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM", "1");
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_CENTER", "40,70");
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_CENTER", "40,170");
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_CENTER", "x");
    check("center: set, bad values ignored", g_zoomX == 40 && g_zoomY == 70);

    zoom_start();
    check("on: port open, marker there", g_zoomSock >= 0 && marker());
    check("no step, no change", !zoom_poll());

    roll(-1);
    check("one step in", zoom_poll() && g_zoomLevel == 1);
    zoom_coords(whole, t);
    check("1.1 times larger", fabsf((t[2] - t[0]) * 1.1f - 1.0f) < 1e-5f &&
                              fabsf((t[5] - t[1]) * 1.1f - 1.0f) < 1e-5f);
    roll(1);
    check("one step out", zoom_poll() && g_zoomLevel == 0);
    roll(3);
    check("never wider than the picture", !zoom_poll() && g_zoomLevel == 0);
    roll(-32);
    check("stops at the largest", zoom_poll() && g_zoomLevel == ZOOM_MAX_LEVEL);

    for (int k = 0; k < 2; ++k) {
        const float* in = k ? margins : whole;
        zoom_coords(in, t);
        bool inside = true;
        for (int i = 0; i < 8; i += 2)
            inside = inside && t[i] >= in[0] && t[i] <= in[4] && t[i + 1] >= in[1] && t[i + 1] <= in[5];
        check(k ? "with margins: inside the picture" : "inside the picture", inside);
        check("the center stays put", fabsf((t[0] + (t[4] - t[0]) * 0.4f) - (in[0] + (in[4] - in[0]) * 0.4f)) < 1e-5f &&
                                      fabsf((t[1] + (t[5] - t[1]) * 0.7f) - (in[1] + (in[5] - in[1]) * 0.7f)) < 1e-5f);
    }

    sendRaw("MZ01", 4);
    sendRaw("", 0);
    sendRaw("XX01\0\0\0\1", 8);
    roll(33);
    check("other datagrams ignored", !zoom_poll() && g_zoomLevel == ZOOM_MAX_LEVEL);
    sendRaw("", 0);
    roll(2);
    check("and don't block the next step", zoom_poll() && g_zoomLevel == ZOOM_MAX_LEVEL - 2);

    /* the turn card's and the arrival card's place, drawn as they are */
    const float window[12] = {-1, 0.5f, 0, 1, 0.5f, 0, 1, -0.5f, 0, -1, -0.5f, 0};
    const char* bad[] = {"", "x", "10,10,20", "90,0,20,10", "0,0,0,10", "0,0,10,10/", "0,0,10,10;0,0,10,10",
                         "0,0,9,9/0,0,9,9/0,0,9,9/0,0,9,9/0,0,9,9"};
    for (size_t i = 0; i < sizeof bad / sizeof *bad; ++i) zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_KEEP", bad[i]);
    check("kept areas: none as shipped, bad lines ignored", zoom_keeps() == 0);
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_KEEP", "25,0,50,20/0,50,100,50");
    check("two kept areas", zoom_keeps() == 2);
    /* window: the picture is 1000 x 250 of a 1000 x 500 window */
    float v[ZOOM_KEEP_POINTS * 3], kt[ZOOM_KEEP_POINTS * 2];
    for (int k = 0; k < 2; ++k) {
        const float* in = k ? margins : whole;
        zoom_keep_coords(0, window, in, 1000, 500, v, kt);
        float l = 9, r = -9, top = 9, bot = -9;
        bool same = true, convex = true;
        for (int p = 0; p < ZOOM_KEEP_POINTS; ++p) {
            float x = (v[p * 3] + 1) / 2, y = 0.5f - v[p * 3 + 1];
            l = fminf(l, x); r = fmaxf(r, x); top = fminf(top, y); bot = fmaxf(bot, y);
            same = same && fabsf(kt[p * 2] - (in[0] + (in[4] - in[0]) * x)) < 1e-5f &&
                   fabsf(kt[p * 2 + 1] - (in[1] + (in[5] - in[1]) * y)) < 1e-5f;
            int q = (p + 1) % ZOOM_KEEP_POINTS, o = (p + 2) % ZOOM_KEEP_POINTS;
            convex = convex && (v[q * 3] - v[p * 3]) * (v[o * 3 + 1] - v[q * 3 + 1]) -
                               (v[q * 3 + 1] - v[p * 3 + 1]) * (v[o * 3] - v[q * 3]) <= 1e-6f;
        }
        check(k ? "with margins too" : "a kept area: same place, same size", same);
        check("fills its area, no more", fabsf(l - 0.25f) < 1e-5f && fabsf(r - 0.75f) < 1e-5f &&
                                         fabsf(top) < 1e-5f && fabsf(bot - 0.2f) < 1e-5f);
        check("a shape a triangle fan can draw", convex);
    }
    check("corners are round: 10 pixels both ways", fabsf(v[0] - -0.5f) < 1e-5f && fabsf(v[1] - 0.46f) < 1e-5f &&
          fabsf(v[(ZOOM_KEEP_ARC - 1) * 3] - -0.48f) < 1e-5f && fabsf(v[(ZOOM_KEEP_ARC - 1) * 3 + 1] - 0.5f) < 1e-5f);
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_KEEP", "32,80,37,6");
    zoom_keep_coords(0, window, whole, 1000, 500, v, kt);
    check("a low area gets round ends", fabsf(v[1] - (0.5f - 0.83f)) < 1e-5f);
    roll(32);
    check("not drawn over the whole picture", zoom_poll() && zoom_keeps() == 0);

    zoom_stop();
    check("stopped: port closed, marker gone", g_zoomSock < 0 && !marker());

    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_START", "5");
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_START", "9");
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_START", "-1");
    check("start level waits for the first picture", g_zoomLevel == 0);
    zoom_start();
    check("starts at the set level, bad values ignored", g_zoomLevel == 5);
    roll(5);
    check("and goes out from there", zoom_poll() && g_zoomLevel == 0);
    zoom_stop();

    /* by speed: level 5 up to 50 km/h, the whole picture from 110 on */
    uint64_t at = 1;
    #define DRIVE(kmh, s) do { for (int i_ = 0; i_ < (s) * 10; ++i_, at += 100000) zoom_speed(kmh, at); } while (0)
    zoom_start();
    DRIVE(130, 10);
    check("speed: nothing without the setting", g_zoomLevel == 5);
    zoom_stop();
    const char* badSpeed[] = {"", "x", "50", "110,50", "50,50", "-1,50", "50,301"};
    for (size_t i = 0; i < sizeof badSpeed / sizeof *badSpeed; ++i)
        zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_SPEED", badSpeed[i]);
    check("speed: bad values ignored", g_zoomTo == 0);
    zoom_conf_key("CLUSTERMAP_CARPLAY_PICTURE_ZOOM_SPEED", "50,110");
    check("speed: not while the port is closed", !zoom_speed(130, at));
    zoom_start();
    DRIVE(0, 5);
    DRIVE(50, 5);
    check("speed: in town, the start level", g_zoomLevel == 5);
    DRIVE(130, 1);
    check("speed: one level a second", g_zoomLevel == 4);
    DRIVE(130, 9);
    check("speed: on the motorway, the whole picture", g_zoomLevel == 0);
    DRIVE(-1, 5);
    check("speed: unknown, it stays", g_zoomLevel == 0);
    DRIVE(80, 9);
    int mid = g_zoomLevel, moves = 0;
    for (int i = 0; i < 200; ++i, at += 1000000) moves += zoom_speed(i % 2 ? 79 : 81, at);
    check("speed: in between, and steady there", (mid == 2 || mid == 3) && moves == 0);
    DRIVE(50, 9);
    roll(-2);
    check("speed: the roller moves it", zoom_poll() && g_zoomLevel == 7);
    DRIVE(130, 9);
    check("speed: and stays as an offset", g_zoomLevel == 2);
    roll(9);
    zoom_poll();
    DRIVE(0, 9);
    check("speed: back from the roller's end", g_zoomLevel == 5);
    zoom_stop();
    zoom_start();
    check("speed: a new start forgets the roller", g_zoomLevel == 5 && g_zoomOffset == 0);
    zoom_stop();

    printf(fails ? "PICTURE_ZOOM_FAILED %d\n" : "PICTURE_ZOOM_OK\n", fails);
    return fails != 0;
}
