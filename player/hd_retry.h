/*
 * When the unit's decoder gives up on a 720p/1080p cockpit picture, try again
 * by itself instead of waiting for a restart (#354, #169).
 *
 * The failures seen are single pictures (a too large one, or the black ones
 * Waze sends while it is offline at the start), not a frame the unit can never
 * decode. Up to v1.2.24 one failure left the car's map up until the next boot:
 * /tmp/clustermap-hd.failed made every later player on that boot sit idle.
 *
 * Now the file also holds how many failures there were and when. The next
 * player waits, longer each time, and then runs as usual. The cockpit keeps
 * the car's map meanwhile: a player switches it only once a picture decoded.
 * Only for a map that failed in its first two minutes: one that fails during
 * the drive gives way to the car's map once, and that stays (CONTRIBUTING
 * rule 17). Four tries, because the hook stops starting players after five that ended
 * early (FC_SPAWN_LIMIT). After the last one it is as before: the car's map,
 * and the smaller frame saved for the next connection.
 *
 * Pure logic, no I/O: the player and tests/hd_retry_test.cc share it.
 */
#ifndef HD_RETRY_H
#define HD_RETRY_H
#include <stdint.h>
#include <stdio.h>

#define HD_RETRY_MAX 4u
#define HD_RETRY_START_S 120u    /* played longer than this: no more tries */

struct HdFailed { int w, h; unsigned fails; uint64_t at_s; };

/* A file from an older player has the size only: one failure, long ago. */
static inline bool hd_failed_parse(const char* text, HdFailed* f) {
    unsigned long long at = 0;
    f->fails = 1u;
    int n = sscanf(text, "%dx%d %u %llu", &f->w, &f->h, &f->fails, &at);
    f->at_s = (uint64_t)at;
    if (f->fails == 0u) f->fails = 1u;
    return n >= 2;
}

/* Seconds to wait before try number `fails` (1..HD_RETRY_MAX); 0 = no more tries. */
static inline unsigned hd_retry_wait(unsigned fails) {
    static const unsigned waits[HD_RETRY_MAX] = { 30u, 60u, 120u, 240u };
    return fails >= 1u && fails <= HD_RETRY_MAX ? waits[fails - 1u] : 0u;
}

/* The count after a new failure; played_s: how long this player's map had
 * been up. Past the start it is one more than the last try: no more tries. */
static inline unsigned hd_fail_count(const HdFailed* before, uint64_t played_s) {
    if (played_s > HD_RETRY_START_S) return HD_RETRY_MAX + 1u;
    return before ? before->fails + 1u : 1u;
}

/* Seconds still to wait at now_s; 0 = go. */
static inline uint64_t hd_retry_left(const HdFailed* f, uint64_t now_s) {
    uint64_t due = f->at_s + hd_retry_wait(f->fails);
    return now_s >= due ? 0u : due - now_s;
}
#endif
