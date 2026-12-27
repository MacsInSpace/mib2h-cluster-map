#ifndef NAV_ROUTE_H
#define NAV_ROUTE_H

/*
 * Android Auto 1.6+ route data for the route tile (player/route_tile.h) as
 * /tmp/clustermap-route.state. See nav_route.c.
 */

/*
 * No road names and no addresses: the messages carry them, the tile does not
 * draw them, and Save logs copies the file (CONTRIBUTING, rule 6).
 */

/* Internal to the hook: never exported, so nothing in gal can bind to it. */
#define NAV_ROUTE_HIDDEN __attribute__((visibility("hidden")))

#define NAV_ROUTE_PATH "/tmp/clustermap-route.state"
#define NAV_ROUTE_SHORT_MAX 32u

typedef struct nav_route {
    unsigned seq;          /* +1 on every change of what the file says */
    int status;            /* the last 0x8003 status, -1 none yet this session */
    int active;            /* 1 while a route is on (status 1 or 3, or data without a status) */
    int rerouting;         /* 0x8003 status 3 */
    /* 0x8007 NavigationCurrentPosition */
    int dest_present;      /* a destination distance */
    unsigned dest_m, dest_units;
    char dest_text[NAV_ROUTE_SHORT_MAX];   /* the phone's own, e.g. "21 km" */
    int left_present;      /* seconds to arrival */
    unsigned left_s;
    char eta[NAV_ROUTE_SHORT_MAX];         /* the phone's own clock, e.g. "18:26" */
    /* 0x8006 NavigationState */
    unsigned steps;        /* how many steps the last 0x8006 had */
    int then_present;      /* steps[1]: the turn after the next */
    unsigned then_type, then_exit, then_angle;
} nav_route;

NAV_ROUTE_HIDDEN void nav_route_reset(nav_route *s);

/*
 * One message from the NavigationStatus service as the phone sent it, before
 * nav_translate, starting with its two-byte id: 0x8003 status, 0x8006 state,
 * 0x8007 position.
 * Returns 1 if the state changed, 0 if not, -1 if the message is not one of these.
 */
NAV_ROUTE_HIDDEN int nav_route_feed(nav_route *s, const unsigned char *m, unsigned n);

/* The file's text, NUL-terminated if it fits; returns its length. */
NAV_ROUTE_HIDDEN unsigned nav_route_format(const nav_route *s, char *buf, unsigned cap);

#endif
