/* Host test for src/nav_route.c: cc -I src tests/nav_route_test.c src/nav_route.c */
#include <stdio.h>
#include <string.h>
#include "nav_route.h"

static int failures;

static void check(int ok, const char *name)
{
    printf("%s %s\n", ok ? "PASS" : "FAIL", name);
    if (!ok) ++failures;
}

/* ---- a small protobuf writer -------------------------------------------- */
typedef struct { unsigned char b[512]; unsigned n; } msg;

static void var(msg *m, unsigned v)
{
    while (v >= 128u) { m->b[m->n++] = (unsigned char)(0x80u | (v & 0x7fu)); v >>= 7; }
    m->b[m->n++] = (unsigned char)v;
}
static void num(msg *m, unsigned f, unsigned v) { var(m, f << 3); var(m, v); }
static void raw(msg *m, unsigned f, const void *p, unsigned n)
{
    var(m, (f << 3) | 2u);
    var(m, n);
    memcpy(m->b + m->n, p, n);
    m->n += n;
}
static void str(msg *m, unsigned f, const char *s) { raw(m, f, s, (unsigned)strlen(s)); }
static void sub(msg *m, unsigned f, const msg *o) { raw(m, f, o->b, o->n); }
static msg start(unsigned id)
{
    msg m;
    m.n = 0u;
    if (id != 0u) { m.b[m.n++] = (unsigned char)(id >> 8); m.b[m.n++] = (unsigned char)id; }
    return m;
}

static msg status(unsigned v) { msg m = start(0x8003u); num(&m, 1u, v); return m; }

/* A step: a turn of this type, "Turn onto Secret road", the road's name. */
static msg step(unsigned type, unsigned exit_no)
{
    msg s = start(0u), man = start(0u), cue = start(0u), road = start(0u);
    num(&man, 1u, type);
    if (exit_no) num(&man, 2u, exit_no);
    str(&cue, 1u, "Turn onto SecretRoad");
    str(&road, 1u, "SecretRoad");
    sub(&s, 1u, &man);
    sub(&s, 2u, &cue);
    sub(&s, 4u, &road);
    return s;
}

static msg state(int steps)
{
    msg m = start(0x8006u), a = step(4u, 0u), b = step(11u, 3u), d = start(0u);
    sub(&m, 1u, &a);
    if (steps > 1) sub(&m, 1u, &b);
    str(&d, 1u, "SecretAddress 5");
    sub(&m, 2u, &d);
    return m;
}

static msg position(unsigned left_s, unsigned dest_m, const char *text, const char *eta)
{
    msg m = start(0x8007u), st = start(0u), sd = start(0u), d = start(0u), dd = start(0u), road = start(0u);
    num(&sd, 1u, 450u);
    str(&sd, 2u, "450 m");
    sub(&st, 1u, &sd);
    num(&st, 2u, 40u);
    sub(&m, 1u, &st);
    num(&dd, 1u, dest_m);
    str(&dd, 2u, text);
    num(&dd, 3u, 2u);
    sub(&d, 1u, &dd);
    str(&d, 2u, eta);
    num(&d, 3u, left_s);
    sub(&m, 2u, &d);
    str(&road, 1u, "SecretRoad");
    sub(&m, 3u, &road);
    return m;
}

static nav_route g;
static char text[512];
static int feed(msg m)
{
    int r = nav_route_feed(&g, m.b, m.n);
    unsigned n = nav_route_format(&g, text, sizeof text);
    check(n < sizeof text, "the file fits");
    check(strstr(text, "Secret") == NULL, "no road name and no address in the file");
    return r;
}
static int has(const char *s) { return strstr(text, s) != NULL; }

int main(void)
{
    msg m;
    unsigned i;
    nav_route_reset(&g);

    check(feed(status(1u)) == 1 && has("active=1\n"), "status 1: a route is on");
    check(feed(position(1620u, 21000u, "21", "18:26")) == 1, "a position changes the state");
    check(has("left_s=1620\ndest_m=21000\ndest_units=2\ndest_text=21\neta=18:26\n"), "time, distance and arrival");
    check(has("then_type=-1\n"), "no step after the next yet");
    check(feed(position(1620u, 21000u, "21", "18:26")) == 0, "the same again changes nothing");
    check(feed(state(2)) == 1 && has("steps=2\nthen_type=11\nthen_exit=3\n"), "the turn after the next");
    check(feed(state(1)) == 1 && has("steps=1\nthen_type=-1\n"), "one step only: no turn after it");
    check(feed(status(3u)) == 1 && has("rerouting=1\n") && has("left_s=1620\n"), "rerouting keeps the numbers");
    check(feed(position(1800u, 23000u, "23", "18:29")) == 1 && has("left_s=1800\n") && has("eta=18:29\n"),
          "the new route's numbers");
    check(feed(status(2u)) == 1 && has("active=0\n") && !has("left_s"), "the route's end takes everything away");
    check(feed(position(60u, 500u, "500", "18:30")) == 0, "data after the end is not a route");

    /* No status at all: the data alone says a route is on. */
    nav_route_reset(&g);
    check(feed(position(60u, 500u, "500", "18:30")) == 1 && has("active=1\n"), "data without a status: a route");

    m = start(0x8004u);
    check(nav_route_feed(&g, m.b, m.n) == -1, "another message is not ours");
    check(nav_route_feed(&g, m.b, 1u) == -1, "a message too short for its id");

    /* Cut anywhere, a message never reads past its end or breaks the lines. */
    for (i = 2u, m = position(1620u, 21000u, "21 km", "18:26"); i < m.n; ++i) {
        msg c = m;
        memset(c.b + i, 0xff, sizeof c.b - i);
        nav_route_feed(&g, c.b, i);
        (void)nav_route_format(&g, text, sizeof text);
        if (strstr(text, "end=") == NULL || strstr(text, "Secret") != NULL) break;
    }
    check(i == m.n, "a cut message stays harmless");

    /* A text can't add lines of its own. */
    nav_route_reset(&g);
    feed(position(60u, 500u, "5\nactive=0", "1=2"));
    check(!has("\nactive=0") && has("eta=1 2\n"), "control characters and = become spaces");

    printf("%s\n", failures ? "FAILED" : "NAV_ROUTE_OK");
    return failures ? 1 : 0;
}
