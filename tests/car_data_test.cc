/*
 * Car data's placing, showing and drawing (player/car_data.h) on a host, with
 * a small software stand-in for the GL calls, so the picture itself is there
 * to check:
 *  - the A6/A7 C7.5's 800x298 window: round, along the rev counter; any
 *    other: horizontal; CLUSTERMAP_CAR_DATA_STYLE; placed by the settings and
 *    by the knob's file; mirrored right of the middle;
 *  - the day look on a light map, the night look on a dark one;
 *  - the bar follows the consumption right now, its number beside it; standing
 *    l/h and an empty bar, both empty while not known; a boost's number shows only with boost;
 *  - values the car never sends are "--" first and left out later; nothing at
 *    all: nothing drawn; a half-written file: the last values stay;
 *  - no bar where none is asked for; an average of another fuel;
 *  - OFF, and the settings read again.
 *
 * It writes the feature's /tmp files, so it runs in a folder of its own.
 * With arguments it draws a picture instead:
 *   car_data_test in.ppm out.ppm style kind value full fuel altitude [size left top]
 */
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#include <vector>

typedef unsigned int GLuint;
typedef int GLint;
typedef float GLfloat;
#define GL_BLEND 0x0BE2
#define GL_SRC_ALPHA 0x0302
#define GL_ONE_MINUS_SRC_ALPHA 0x0303
#define GL_TEXTURE0 0x84C0
#define GL_TEXTURE3 0x84C3
#define GL_TEXTURE_2D 0x0DE1
#define GL_RGBA 0x1908
#define GL_UNSIGNED_BYTE 0x1401
#define GL_FLOAT 0x1406
#define GL_FALSE 0
#define GL_TRIANGLE_STRIP 5
static void glActiveTexture(int) {}
static void glBlendFunc(int, int) {}
static void glDisable(int) {}
static void glEnable(int) {}
static void glDisableVertexAttribArray(GLint) {}
static void glEnableVertexAttribArray(GLint) {}
static void glUniform1i(GLint, int) {}
static void glUseProgram(GLuint) {}

struct Tex { int w, h; std::vector<unsigned char> px; };
static std::vector<Tex> g_tex(1);
static std::vector<unsigned char> g_fb;      /* RGB, row 0 at the top */
static int g_w, g_h, g_bound, g_quads, g_strips;
static float g_tint[4];
static const float *g_posPtr, *g_uvPtr;
static void glDeleteTextures(int, const GLuint* t) { g_tex[*t].px.clear(); }
static void glBindTexture(int, GLuint t) { g_bound = (int)t; }
static void glUniform4f(GLint, float r, float g, float b, float a) { g_tint[0] = r; g_tint[1] = g; g_tint[2] = b; g_tint[3] = a; }
static void glVertexAttribPointer(GLint loc, int, int, int, int, const GLfloat* p) { if (loc == 0) g_posPtr = p; else g_uvPtr = p; }
static void glReadPixels(int x, int glY, int, int, int, int, void* out) {
    unsigned char* p = (unsigned char*)out;
    memcpy(p, &g_fb[((size_t)(g_h - 1 - glY) * g_w + x) * 3], 3);
    p[3] = 255;
}
static void texel(const Tex& t, float u, float v, float* c) {
    float x = u * t.w - 0.5f, y = v * t.h - 0.5f;
    int x0 = (int)floorf(x), y0 = (int)floorf(y);
    float fx = x - x0, fy = y - y0;
    for (int k = 0; k < 4; ++k) c[k] = 0;
    for (int j = 0; j < 2; ++j) for (int i = 0; i < 2; ++i) {
        int xx = x0 + i < 0 ? 0 : x0 + i >= t.w ? t.w - 1 : x0 + i, yy = y0 + j < 0 ? 0 : y0 + j >= t.h ? t.h - 1 : y0 + j;
        float f = (i ? fx : 1 - fx) * (j ? fy : 1 - fy);
        for (int k = 0; k < 4; ++k) c[k] += f * t.px[((size_t)yy * t.w + xx) * 4 + k];
    }
}
static void triangle(const float* p, const float* q) {   /* window pixels, uv; three of each */
    float d = (p[2] - p[0]) * (p[5] - p[1]) - (p[4] - p[0]) * (p[3] - p[1]);
    if (d == 0) return;
    for (int y = 0; y < g_h; ++y) for (int x = 0; x < g_w; ++x) {
        float px = x + 0.5f, py = y + 0.5f;
        float b = ((px - p[0]) * (p[5] - p[1]) - (p[4] - p[0]) * (py - p[1])) / d;
        float c = ((p[2] - p[0]) * (py - p[1]) - (px - p[0]) * (p[3] - p[1])) / d, a = 1 - b - c;
        if (a < 0 || b < 0 || c < 0 || (d > 0 ? c == 0 : b == 0)) continue;
        float t[4];
        texel(g_tex[g_bound], a * q[0] + b * q[2] + c * q[4], a * q[1] + b * q[3] + c * q[5], t);
        float al = t[3] / 255.0f * g_tint[3];
        unsigned char* f = &g_fb[((size_t)y * g_w + x) * 3];
        for (int k = 0; k < 3; ++k) f[k] = (unsigned char)(t[k] * g_tint[k] * al + f[k] * (1 - al) + 0.5f);
    }
}
static void glDrawArrays(int, int, int n) {
    g_strips++;
    std::vector<float> p(n * 2);
    for (int i = 0; i < n; ++i) { p[i * 2] = (g_posPtr[i * 2] + 1) / 2 * g_w; p[i * 2 + 1] = (1 - g_posPtr[i * 2 + 1]) / 2 * g_h; }
    for (int i = 0; i + 2 < n; ++i) triangle(&p[i * 2], g_uvPtr + i * 2);
}

static bool g_talk = false;
#define LOG(...) do { if (g_talk) { printf("      log: " __VA_ARGS__); printf("\n"); } } while (0)
#define LOGE(...) (printf("FAIL  error logged: " __VA_ARGS__), printf("\n"), g_errors++)
static int g_errors;

static GLuint g_splashProg = 1;
static GLint g_splashTexLoc = 0, g_splashPos = 0, g_splashUv = 1, g_splashTintLoc = 0;
static bool g_splashOn = false;
static bool splash_active() { return g_splashOn; }
static bool overlay_program() { return true; }
static float g_minX, g_minY, g_maxX, g_maxY;   /* what was drawn this frame */
static void splash_quad(float x0, float y0, float x1, float y1, int, int, GLuint tex, float r, float g, float b, float a) {
    const Tex& t = g_tex[tex];
    g_quads++;
    if (x0 < g_minX) g_minX = x0;
    if (y0 < g_minY) g_minY = y0;
    if (x1 > g_maxX) g_maxX = x1;
    if (y1 > g_maxY) g_maxY = y1;
    for (int y = (int)y0; y < (int)y1; ++y) for (int x = (int)x0; x < (int)x1; ++x) {
        if (x < 0 || y < 0 || x >= g_w || y >= g_h) continue;
        float c[4];
        texel(t, (x + 0.5f - x0) / (x1 - x0), (y + 0.5f - y0) / (y1 - y0), c);
        float al = c[3] / 255.0f * a, tint[3] = { r, g, b };
        unsigned char* f = &g_fb[((size_t)y * g_w + x) * 3];
        for (int k = 0; k < 3; ++k) f[k] = (unsigned char)(c[k] * tint[k] * al + f[k] * (1 - al) + 0.5f);
    }
}
static GLuint splash_texture(int w, int h, const unsigned char* px) {
    Tex t = { w, h, std::vector<unsigned char>(px, px + (size_t)w * h * 4) };
    g_tex.push_back(t);
    return (GLuint)g_tex.size() - 1;
}

static bool g_badgeOn = false, g_routeOn = false, g_carOn = true;
#define BADGE_CONF_FILE "gal_dualscreen.conf"   /* the installed settings, in the test's folder */
#include "../player/picture.h"
#include "../player/badge.h"
#include "../player/route_tile.h"
#include "../player/car_data.h"

static int fails;
static void check(const char* what, long got, long want) {
    if (got == want) { printf("ok    %s\n", what); return; }
    printf("FAIL  %s: got %ld, want %ld\n", what, got, want);
    fails++;
}
static void state(const char* line) {
    FILE* f = fopen(CAR_STATE, "w");
    fprintf(f, "%s\n", line);
    fclose(f);
}
static uint64_t g_now = 1000000000ULL;
static std::vector<unsigned char> g_map;
static void window(int w, int h, int grey) { g_w = w; g_h = h; g_map.assign((size_t)w * h * 3, (unsigned char)grey); }
/* One frame of a video at 20 a second; true if anything was drawn. */
static bool frame(int us = 50000) {
    g_fb = g_map;
    g_now += us;
    std::vector<unsigned char> luma((size_t)g_w * g_h);
    for (size_t i = 0; i < luma.size(); ++i) luma[i] = (g_map[i * 3] * 299 + g_map[i * 3 + 1] * 587 + g_map[i * 3 + 2] * 114) / 1000;
    picture_note(&luma[0], g_w, g_h, g_now);
    g_quads = g_strips = 0;
    g_minX = g_minY = 1e6f; g_maxX = g_maxY = -1;
    car_draw(g_w, g_h, g_now);
    return g_quads > 0;
}
static void run(int seconds) { for (int i = 0; i < seconds * 20; ++i) { if (i % 20 == 0) utimes(CAR_STATE, NULL); frame(); } }
/* How far the bar is filled: the furthest u whose middle is not the track. */
static float filled() {
    CarShape s = car_shape(g_carWhere[6], g_carWhere[4], g_carWhere[5], g_carWhere[2] + g_carWhere[4] / 2 > g_w / 2);
    std::vector<unsigned char> got = g_fb;
    float last = 0;
    for (int i = 1; i < 200; ++i) {
        float x, y;
        car_point(s, i / 200.0f, 0, &x, &y);
        const unsigned char* p = &got[((size_t)(int)(g_carWhere[3] + y) * g_w + (int)(g_carWhere[2] + x)) * 3];
        int hi = p[0] > p[1] ? p[0] : p[1], lo = p[2] < p[0] ? p[2] : p[0];
        if (hi - lo > 80) last = i / 200.0f; else if (last > 0 && i / 200.0f - last > 0.05f) break;
    }
    return last;
}
/* The bar's colour at u: red, yellow or green. */
static char colour(float u) {
    CarShape s = car_shape(g_carWhere[6], g_carWhere[4], g_carWhere[5], g_carWhere[2] + g_carWhere[4] / 2 > g_w / 2);
    float x, y;
    car_point(s, u, 0, &x, &y);
    const unsigned char* p = &g_fb[((size_t)(int)(g_carWhere[3] + y) * g_w + (int)(g_carWhere[2] + x)) * 3];
    return p[0] > 150 ? p[1] > 120 ? 'y' : 'r' : p[1] > 100 ? 'g' : '-';
}
static bool ppm(const char* path) {
    FILE* f = fopen(path, "rb");
    if (!f || fscanf(f, "P6 %d %d 255", &g_w, &g_h) != 2) return false;
    fgetc(f);
    g_map.resize((size_t)g_w * g_h * 3);
    bool ok = fread(&g_map[0], 1, g_map.size(), f) == g_map.size();
    fclose(f);
    return ok;
}

int main(int argc, char** argv) {
    unlink(CAR_PLACE); unlink(CAR_MOVE); unlink(CAR_WHERE); unlink(CAR_STATE);
    if (argc >= 9) {
        if (!ppm(argv[1])) return 1;
        char line[128];
        g_carStyle = atoi(argv[3]);
        if (argc >= 12) { g_carSize = atoi(argv[9]); g_carLeft = atoi(argv[10]); g_carTop = atoi(argv[11]); }
        snprintf(line, sizeof line, "7 %s %s %s %s 0 %s 7", argv[4], argv[5], argv[6], argv[7], argv[8]);
        state(line);
        g_talk = true;
        run(3);
        FILE* f = fopen(argv[2], "wb");
        fprintf(f, "P6 %d %d 255\n", g_w, g_h);
        fwrite(&g_fb[0], 1, g_fb.size(), f);
        fclose(f);
        return 0;
    }

    window(800, 298, 40);
    check("no data: nothing drawn", frame(), 0);
    check("no data: its place is known", access(CAR_WHERE, F_OK), 0);
    state("1 5 100 200 74 0 185 1");
    run(3);
    check("C7.5: drawn", frame(), 1);
    check("C7.5: round", g_carWhere[6], CAR_ROUND);
    check("C7.5: its place", g_carWhere[2] * 1000 + g_carWhere[3], 135113);
    check("C7.5: right of the sign's column, above the bottom", g_minX >= 129 && g_maxY <= 262, 1);
    /* left of both (from 262), and the label is lower (from 254) */
    check("C7.5: clear of the turn card and the street label", g_maxX - CAR_PAD < 262 && g_minY > 79 && g_maxY - CAR_PAD <= 254, 1);
    check("night look on a dark map", g_carDay, 0);
    float at = filled();
    check("bar: half at 10 l/100 km", at > 0.44f && at < 0.56f, 1);
    check("consumption right now: its number shows", g_quads, 4);
    state("1 5 4 200 74 0 185 1");
    run(5);
    check("rolling: next to nothing still has its number", g_quads, 4);
    state("1 5 -99999 200 74 0 185 1");
    run(1);
    check("standing: the number fades", g_quads, 4);
    run(3);
    check("standing: an empty bar, no number", g_quads == 3 && filled() < 0.05f, 1);
    state("1 6 12 200 74 0 185 1");
    run(1);
    check("standing, litres an hour: a number, an empty bar", g_quads == 4 && filled() < 0.05f, 1);
    state("1 7 83 200 74 0 185 1");
    run(5);
    check("an estimate: about", strncmp(g_carText[2].key, "~8.3|l/100|", 11), 0);
    check("an estimate: its bar", filled() > 0.36f && filled() < 0.47f, 1);
    state("1 5 83 200 74 0 185 1");
    run(1);
    check("measured: no more", strncmp(g_carText[2].key, "8.3|l/100|", 10), 0);
    state("1 6 12 200 74 0 185 1");
    run(1);
    check("in l/h", strstr(g_carText[2].key, "1.2|l/h|") != NULL, 1);
    state("1 5 -99999 200 74 0 185 1");
    frame(200000);
    check("fading out it keeps its unit", strstr(g_carText[2].key, "1.2|l/h|") != NULL, 1);
    state("1 1 80 160 74 0 185 1");
    run(3);
    check("boost: its number shows", g_quads, 4);
    state("2 1 0 160 74 0 185 2");
    run(3);
    check("no boost: no number", g_quads, 3);
    check("no boost: an empty bar", filled() < 0.05f, 1);
    state("3 1 160 160 74 0 185 3");
    frame(200000);
    float first = filled();
    run(2);
    check("the bar glides", first > 0.05f && first < filled(), 1);
    check("full boost: a full bar", filled() > 0.95f, 1);
    {   /* its colours, on the full bar: at 4, 10 and 16 l/100 km */
        CarShape s = car_shape(CAR_ROUND, g_carWhere[4], g_carWhere[5], false);
        const float at[3] = { 0.20f, 0.50f, 0.80f };
        int c[3][3];
        for (int i = 0; i < 3; ++i) {
            float x, y;
            car_point(s, at[i] + 0.012f * (i == 1), 0, &x, &y);
            for (int k = 0; k < 3; ++k) c[i][k] = g_fb[((size_t)(int)(g_carWhere[3] + y) * g_w + (int)(g_carWhere[2] + x)) * 3 + k];
        }
        check("green at first", c[0][1] > 180 && c[0][0] < 80, 1);
        check("yellow at 10 l/100 km", c[1][0] > 220 && c[1][1] > 160 && c[1][2] < 80, 1);
        check("red from 15", c[2][0] > 220 && c[2][1] < 100, 1);
    }
    {   /* the bar's end moves to 40 l/100 km and back; value, marks and colours with it */
        state("3 5 160 200 74 0 185 3");
        run(3);
        float before = filled();
        state("3 5 160 400 74 0 185 3");
        run(0);
        frame(100000); frame(50000);
        float early = filled(), last = early, most = 0;
        for (int i = 0; i < 20; ++i) { frame(); float f = filled(); if (last - f > most) most = last - f; last = f; }
        check("16 of 20 l/100 km", before > 0.77f && before < 0.83f, 1);
        check("the end moves to 40: softly at first", before - early < 0.20f, 1);
        check("in small steps", most < 0.09f, 1);
        check("and is there after about a second", last > 0.37f && last < 0.43f, 1);
        CarShape s = car_shape(CAR_ROUND, g_carWhere[4], g_carWhere[5], false);
        float x, y;
        car_point(s, 0.265f, 0, &x, &y);
        const unsigned char* p = &g_fb[((size_t)(int)(g_carWhere[3] + y) * g_w + (int)(g_carWhere[2] + x)) * 3];
        check("yellow is still at 10", p[0] > 200 && p[1] > 130 && p[2] < 80, 1);
        state("3 5 600 400 74 0 185 3");
        run(3);
        check("more than the end: a full bar", filled() > 0.95f, 1);
        state("3 5 160 200 74 0 185 3");
        run(2);
        check("back at 20", filled() > 0.77f && filled() < 0.83f, 1);
        state("3 1 160 160 74 0 185 3");
        run(3);
    }
    window(800, 298, 225);
    run(1);
    check("day look on a light map", g_carDay, 1);
    window(800, 298, 40);
    run(1);
    check("night look again", g_carDay, 0);
    state("4 1 20 160 99 0 9");
    run(1);
    check("half written: the last values stay", g_car.value, 160);

    /* Only some values, or only the bar. */
    state("5 0 -99999 -99999 74 0 -99999 5");
    g_carShownUs = 0;
    run(3);
    check("altitude not sent yet: --", g_quads, 3);
    run(30);
    check("altitude and the bar never sent: the average alone", g_quads, 1);
    state("6 0 -99999 -99999 -99999 0 -99999 6");
    run(1);
    check("nothing sent at all: nothing drawn", frame(), 0);
    fclose(fopen(CAR_MOVE, "w"));
    frame(300000);
    check("the knob moves it: samples", frame(), 1);
    unlink(CAR_MOVE);
    frame(300000);
    state("7 3 90 180 74 0 185 7");

    char now[16];
    car_now_text(now, sizeof now, 80, 0); check("8 l/100 km", strcmp(now, "8.0"), 0);
    car_now_text(now, sizeof now, 80, 1); check("8 l/100 km in km/l", strcmp(now, "12.5"), 0);
    car_now_text(now, sizeof now, 0, 3); check("rolling, in mpg", strcmp(now, "99"), 0);
    car_now_text(now, sizeof now, 99, 0, true); check("an estimate below 10", strcmp(now, "~9.9"), 0);
    car_now_text(now, sizeof now, 248, 0, true); check("an estimate from 10 on", strcmp(now, "~25"), 0);

    /* The more the better: the bar the other way round. */
    state("2 5 98 200 264 4 1609 2");
    run(3);
    at = filled();
    check("24 of 50 mpg", at > 0.44f && at < 0.52f, 1);
    check("in mpg", strstr(g_carText[2].key, "24.0|mpg|") != NULL, 1);
    check("the altitude in feet", strstr(g_carText[1].key, "5279|ft|") != NULL, 1);
    check("one colour, yellow", colour(0.05f) == 'y' && colour(0.35f) == 'y', 1);
    state("3 5 196 200 264 4 1609 3");
    run(3);
    check("12 mpg: short and red", filled() < 0.30f && colour(0.05f) == 'r', 1);
    state("4 5 0 200 264 4 1609 4");
    run(3);
    check("rolling: full and green", filled() > 0.95f && colour(0.05f) == 'g' && colour(0.90f) == 'g', 1);
    state("5 6 12 200 264 4 1609 5");
    run(3);
    check("standing: empty, gallons an hour", filled() < 0.05f && strstr(g_carText[2].key, "0.3|gal/h|") != NULL, 1);
    state("6 5 98 200 102 1 1609 6");
    run(3);
    at = filled();
    check("km/l: 10.2 of 20, metres", at > 0.46f && at < 0.56f && strstr(g_carText[1].key, "1609|m|") != NULL, 1);
    state("7 5 100 200 74 0 185 7");
    run(3);
    check("l/100 km again: green at first, half", colour(0.05f) == 'g' && filled() > 0.44f && filled() < 0.56f, 1);
    state("7 3 90 180 74 0 185 7");
    frame(300000);

    /* Styles and places. */
    g_carStyle = CAR_FLAT;
    run(3);
    check("C7.5 horizontal: its place", g_carWhere[2] * 1000 + g_carWhere[3], 186210);
    check("C7.5 horizontal: above the street label", g_maxY <= 254, 1);
    state("7 5 178 200 124 0 1850 7");
    run(3);
    check("horizontal: long values side by side", g_carText[2].width + 4 < 0.345f * 206 &&
          0.345f * 206 + g_carText[1].width + 4 < 206 - g_carText[0].width, 1);
    state("7 3 90 180 74 0 185 7");
    run(3);
    check("horizontal: half", filled() > 0.44f && filled() < 0.56f, 1);
    g_carStyle = CAR_ROUND; g_carRight = 10; g_carTop = 20; g_carSize = 120;
    run(3);
    check("right gap", g_carWhere[2], 800 - 10 - 96);
    check("size", g_carWhere[5], 120);
    check("mirrored: stays inside", g_minX >= 694 - 40 && g_maxX <= 800, 1);
    check("mirrored: half", filled() > 0.44f && filled() < 0.56f, 1);
    FILE* f = fopen(CAR_PLACE, "w");
    fputs("-1 128 113 -1 0\n", f);   /* GEM/speed_place.sh's "right" on this window */
    fclose(f);
    run(3);
    float worst = 0;
    CarShape s = car_shape(CAR_ROUND, g_carWhere[4], g_carWhere[5], true);
    for (int i = 0; i <= 20; ++i) {
        float bx, by;
        car_point(s, i / 20.0f, 0, &bx, &by);
        bx += g_carWhere[2] - 912; by += g_carWhere[3] - 268;   /* the right dial, radius 277 */
        float off = fabsf(sqrtf(bx * bx + by * by) - 290);
        if (off > worst) worst = off;
    }
    check("right dial: the bar follows its edge within 2 px", worst < 2.0f, 1);
    check("right dial: clear of the ETA tile and the street label", g_minY > 90 && g_maxY < 262 && g_minX > 500, 1);
    f = fopen(CAR_PLACE, "w");
    fputs("30 -1 40 -1 60\n", f);
    fclose(f);
    frame(300000);
    check("the knob's place wins", g_carWhere[2] * 1000 + g_carWhere[3], 30040);
    check("the knob's size wins", g_carWhere[5], 60);
    unlink(CAR_PLACE);
    g_carStyle = 0; g_carRight = g_carTop = -1; g_carSize = 0;
    const int wins[][2] = { { 1440, 455 }, { 1440, 540 }, { 1280, 480 }, { 800, 480 }, { 480, 272 }, { 320, 240 } };
    for (size_t i = 0; i < sizeof wins / sizeof wins[0]; ++i) {
        char what[64];
        window(wins[i][0], wins[i][1], 40);
        run(2);
        snprintf(what, sizeof what, "%dx%d: horizontal and inside", g_w, g_h);
        check(what, g_carWhere[6] == CAR_FLAT && g_minX >= 0 && g_minY >= -6 && g_maxX <= g_w && g_maxY <= g_h, 1);
        g_carStyle = CAR_ROUND;
        run(2);
        snprintf(what, sizeof what, "%dx%d: round is inside", g_w, g_h);
        check(what, g_quads > 0 && g_minX >= -6 && g_minY >= -6 && g_maxX <= g_w && g_maxY <= g_h, 1);
        g_carStyle = 0;
    }

    /* Hidden and off. */
    window(800, 298, 40);
    check("shown before", frame(), 1);
    g_splashOn = true;
    check("not over the splash", frame(), 0);
    g_splashOn = false;
    f = fopen(BADGE_CONF_FILE, "w");
    fputs("# CLUSTERMAP_CAR_DATA=0\nCLUSTERMAP_CAR_DATA=1\n CLUSTERMAP_CAR_DATA_STYLE=2\r\nCLUSTERMAP_CAR_DATA_BAR=power\n", f);
    fclose(f);
    car_conf_reload(true);
    check("settings: on, horizontal", g_carOn && g_carStyle == 2, 1);
    /* No bar asked for: none in the first seconds either, and none while it is placed. */
    f = fopen(BADGE_CONF_FILE, "w");
    fputs("CLUSTERMAP_CAR_DATA=1\nCLUSTERMAP_CAR_DATA_BAR=off\nCLUSTERMAP_CAR_DATA_LOG=1\n", f);
    fclose(f);
    car_conf_reload(true);
    state("1 0 -99999 -99999 74 0 185 1");
    run(1);
    check("bar off: two values, no bar at the start", g_quads == 2 && g_strips == 0, 1);
    fclose(fopen(CAR_MOVE, "w"));
    run(1);
    check("bar off: nor while it is placed", g_quads == 2 && g_strips == 0, 1);
    unlink(CAR_MOVE);
    f = fopen(BADGE_CONF_FILE, "w");
    fputs("CLUSTERMAP_CAR_DATA=1\n", f);
    fclose(f);
    car_conf_reload(true);
    /* The average of another fuel: the one right now keeps its own unit. */
    state("1 5 60 200 195 18 185 1");
    run(2);
    check("the average in kWh, right now in litres", strstr(g_carText[0].key, "|kWh/100|") && strstr(g_carText[2].key, "|l/100|"), 1);
    f = fopen(BADGE_CONF_FILE, "w");
    fputs("CLUSTERMAP_CAR_DATA=0\n", f);
    fclose(f);
    car_conf_reload(false);
    check("settings: read only when they changed", g_carOn, 1);
    car_conf_reload(true);
    unlink(CAR_WHERE);
    check("off: nothing drawn", frame(), 0);
    check("off: nothing written", access(CAR_WHERE, F_OK), -1);
    sleep(0);
    unlink(CAR_STATE); unlink(BADGE_CONF_FILE);
    check("no errors", g_errors, 0);
    printf(fails ? "%d FAILED\n" : "all ok\n", fails);
    return fails != 0;
}
