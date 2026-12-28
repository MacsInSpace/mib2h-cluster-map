#include "../player/hd_retry.h"
#include <stdlib.h>
#define CHECK(c) do { if (!(c)) { printf("FAILED line %d: %s\n", __LINE__, #c); exit(1); } } while (0)
int main() {
    HdFailed f;
    CHECK(hd_failed_parse("1920x1080\n", &f) && f.w == 1920 && f.h == 1080 && f.fails == 1u && f.at_s == 0u);
    CHECK(hd_failed_parse("1280x720 3 5000\n", &f) && f.fails == 3u && f.at_s == 5000u);
    CHECK(!hd_failed_parse("", &f) && !hd_failed_parse("rubbish", &f));
    /* waits grow, then stop */
    unsigned total = 0;
    for (unsigned n = 1; n <= HD_RETRY_MAX; ++n) {
        CHECK(hd_retry_wait(n) >= 30u && (n == 1u || hd_retry_wait(n) > hd_retry_wait(n - 1u)));
        total += hd_retry_wait(n);
    }
    CHECK(total == 450u && hd_retry_wait(HD_RETRY_MAX + 1u) == 0u && hd_retry_wait(0u) == 0u);
    /* first failure, second, and one during the drive (rule 17: the car's map stays) */
    CHECK(hd_fail_count(NULL, 0u) == 1u);
    f.fails = 2u;
    CHECK(hd_fail_count(&f, 5u) == 3u && hd_retry_wait(hd_fail_count(&f, HD_RETRY_START_S + 1u)) == 0u);
    CHECK(hd_retry_wait(hd_fail_count(NULL, 3600u)) == 0u && hd_fail_count(NULL, HD_RETRY_START_S) == 1u);
    f.fails = 1u; f.at_s = 1000u;
    CHECK(hd_retry_left(&f, 1000u) == 30u && hd_retry_left(&f, 1029u) == 1u && hd_retry_left(&f, 1030u) == 0u);
    printf("hd_retry_test: ok\n");
    return 0;
}
