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
    float v[12];
    zoom_keep_coords(0, window, whole, v, t);
    const float v0[12] = {-0.5f, 0.5f, 0, 0.5f, 0.5f, 0, 0.5f, 0.3f, 0, -0.5f, 0.3f, 0};
    const float t0[8] = {0.25f, 0, 0.75f, 0, 0.75f, 0.2f, 0.25f, 0.2f};
    bool same = true;
    for (int i = 0; i < 12; ++i) same = same && fabsf(v[i] - v0[i]) < 1e-5f;
    for (int i = 0; i < 8; ++i) same = same && fabsf(t[i] - t0[i]) < 1e-5f;
    check("a kept area: same place, same size", same);
    zoom_keep_coords(1, window, margins, v, t);
    check("with margins too", fabsf(t[0] - 0.1f) < 1e-5f && fabsf(t[1] - 0.5f) < 1e-5f &&
                              fabsf(t[4] - 0.9f) < 1e-5f && fabsf(t[5] - 0.8f) < 1e-5f);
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

    printf(fails ? "PICTURE_ZOOM_FAILED %d\n" : "PICTURE_ZOOM_OK\n", fails);
    return fails != 0;
}
