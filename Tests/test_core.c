#include "../Core/JBSLayout.h"
#include "../Core/JBSSession.h"
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static uint64_t checks;
static unsigned geometry_cases, state_steps;
static uint64_t random_state = UINT64_C(0x4a42535f54455354);

#define CHECK(expression) do { \
    ++checks; \
    if (!(expression)) { \
        fprintf(stderr, "FAIL line %d: %s (check=%" PRIu64 ")\n", \
                __LINE__, #expression, checks); \
        exit(EXIT_FAILURE); \
    } \
} while (0)

static uint64_t random64(void) {
    uint64_t x = random_state;
    x ^= x << 13; x ^= x >> 7; x ^= x << 17;
    random_state = x;
    return x;
}

static double unit(void) {
    return (double)(random64() >> 11) * 0x1p-53;
}

static bool close_number(double a, double b) {
    double scale = fmax(1.0, fmax(fabs(a), fabs(b)));
    /* Divide before subtracting to avoid overflow on extreme inputs. */
    return fabs(a / scale - b / scale) <= 64.0 * DBL_EPSILON;
}

static void check_rect(JBSRect rect) {
    CHECK(JBSFiniteRect(rect));
    CHECK(rect.w >= 0.0 && rect.h >= 0.0);
    CHECK(isfinite(rect.x + rect.w));
    CHECK(isfinite(rect.y + rect.h));
}

static bool at_least(double value, double lower) {
    return value >= lower || close_number(value, lower);
}
static bool at_most(double value, double upper) {
    return value <= upper || close_number(value, upper);
}

/* Bounds checks use the scale of the ADDENDS, not just the endpoint.
 * Example: -1693 + 1697 cancels to 4; rounding is set by ~1697, not 4. */
static double rect_scale(JBSRect r) {
    return fmax(1, fmax(fabs(r.x), fmax(fabs(r.y), fmax(r.w,r.h))));
}
static bool within_scaled(double a, double b, double scale) {
    return fabs(a/scale-b/scale) <= 64.0*DBL_EPSILON;
}
static void check_contained(JBSRect outer, JBSRect inner) {
    double scale=fmax(rect_scale(outer),rect_scale(inner));
    check_rect(inner);
    CHECK(inner.x>=outer.x || within_scaled(inner.x,outer.x,scale));
    CHECK(inner.y>=outer.y || within_scaled(inner.y,outer.y,scale));
    CHECK(inner.x+inner.w<=outer.x+outer.w || within_scaled(inner.x+inner.w,outer.x+outer.w,scale));
    CHECK(inner.y+inner.h<=outer.y+outer.h || within_scaled(inner.y+inner.h,outer.y+outer.h,scale));
    CHECK(at_most(inner.w, outer.w));
    CHECK(at_most(inner.h, outer.h));
}

static void geometry_case(JBSRect bounds, JBSInsets safe, double ratio,
                          double divider, JBSRect proposal, bool ordinary) {
    ++geometry_cases;
    JBSRect usable = JBSUsableRect(bounds, safe);
    JBSLayout layout = JBSSplitLayout(bounds, safe, ratio, divider);
    JBSRect floating = JBSFloatingRect(bounds, safe, proposal);
    check_rect(usable);
    check_contained(usable, layout.first);
    check_contained(usable, layout.divider);
    check_contained(usable, layout.second);
    check_contained(usable, floating);
    CHECK(close_number(layout.first.x, usable.x));
    CHECK(close_number(layout.second.x, usable.x));
    CHECK(close_number(layout.divider.x, usable.x));
    CHECK(close_number(layout.first.y, usable.y));
    CHECK(close_number(layout.first.w, usable.w));
    CHECK(close_number(layout.second.w, usable.w));
    CHECK(close_number(layout.divider.w, usable.w));
    CHECK(close_number(layout.first.y + layout.first.h, layout.divider.y));
    CHECK(close_number(layout.divider.y + layout.divider.h, layout.second.y));
    CHECK(within_scaled(layout.second.y + layout.second.h, usable.y + usable.h, rect_scale(usable)));
    /* Sum normalized heights without risking a sum overflow. */
    if (usable.h > 0.0) {
        double sum = layout.first.h / usable.h +
                     layout.divider.h / usable.h + layout.second.h / usable.h;
        CHECK(close_number(sum, 1.0));
    }
    /* Projection should be idempotent, including malformed proposals. */
    JBSRect again = JBSFloatingRect(bounds, safe, floating);
    CHECK(close_number(again.x, floating.x));
    CHECK(close_number(again.y, floating.y));
    CHECK(close_number(again.w, floating.w));
    CHECK(close_number(again.h, floating.h));
    if (ordinary) {
        double expected_ratio = isnan(ratio) ? 0.5 :
                                (ratio < 0.25 ? 0.25 :
                                 ratio > 0.75 ? 0.75 : ratio);
        double expected_divider = (!isfinite(divider) || divider < 0.0) ?
                                   0.0 : fmin(divider, usable.h);
        CHECK(close_number(layout.divider.h, expected_divider));
        CHECK(close_number(layout.first.h,
                           (usable.h - expected_divider) * expected_ratio));
        CHECK(at_least(floating.w, fmin(180.0, usable.w)));
        CHECK(at_least(floating.h, fmin(180.0, usable.h)));
    }
}

static void directed_geometry(void) {
    JBSInsets zero = {0, 0, 0, 0};
    JBSRect screen = {0, 0, 390, 844};
    JBSInsets safe = {47, 0, 34, 0};
    JBSLayout layout = JBSSplitLayout(screen, safe, 0.5, 3);
    CHECK(layout.first.x == 0 && layout.first.y == 47);
    CHECK(layout.first.w == 390 && layout.first.h == 380);
    CHECK(layout.divider.y == 427 && layout.divider.h == 3);
    CHECK(layout.second.y == 430 && layout.second.h == 380);
    JBSRect floating = JBSFloatingRect(screen, safe,
                                       (JBSRect){-900, 9999, 20, 300});
    CHECK(floating.x == 0 && floating.y == 510);
    CHECK(floating.w == 180 && floating.h == 300);
    layout = JBSSplitLayout(screen, safe, NAN, 3);
    CHECK(layout.first.h == 380);
    layout = JBSSplitLayout(screen, safe, INFINITY, 3);
    CHECK(layout.first.h == 570);
    layout = JBSSplitLayout(screen, safe, -INFINITY, 3);
    CHECK(layout.first.h == 190);
    layout = JBSSplitLayout(screen, safe, 0.5, DBL_MAX);
    CHECK(layout.first.h == 0 && layout.second.h == 0);
    CHECK(layout.divider.h == 763);
    floating = JBSFloatingRect((JBSRect){10, 20, 80, 90}, zero,
                               (JBSRect){NAN, INFINITY, NAN, INFINITY});
    CHECK(floating.x == 10 && floating.y == 20);
    CHECK(floating.w == 80 && floating.h == 90);
    JBSRect usable = JBSUsableRect((JBSRect){10, 20, 100, 200},
                                  (JBSInsets){300, 400, 30, 40});
    CHECK(usable.x == 110 && usable.y == 220);
    CHECK(usable.w == 0 && usable.h == 0);
    usable = JBSUsableRect((JBSRect){NAN, INFINITY, -1, -INFINITY}, zero);
    CHECK(usable.x == 0 && usable.y == 0 && usable.w == 0 && usable.h == 0);
    CHECK(JBSFiniteRect((JBSRect){0, 0, -1, -2}));
    CHECK(!JBSFiniteRect((JBSRect){0, 0, NAN, 1}));
    CHECK(!JBSFiniteRect((JBSRect){0, INFINITY, 1, 1}));
    CHECK(JBSClamp(NAN, 1, 2) == 1);
    CHECK(JBSClamp(INFINITY, 1, 2) == 2);
    CHECK(JBSClamp(-INFINITY, 1, 2) == 1);
    CHECK(JBSClamp(1.5, 2, 1) == 1.5);
    CHECK(JBSClamp(10, NAN, INFINITY) == 0);
    CHECK(JBSClamp(-10, -5, NAN) == -5);
    CHECK(JBSClamp(0, -0.0, 0.0) == 0);
    const double sizes[] = {0, 0x1p-1074, DBL_MIN, 1, 179.999, 180,
                            180.001, 359, 390, 844, 1024};
    const double ratios[] = {-INFINITY, -100, 0, 0.249999, 0.25, 0.5,
                             0.75, 0.750001, 1, INFINITY, NAN};
    for (unsigned i = 0; i < sizeof(sizes) / sizeof(sizes[0]); ++i) {
        for (unsigned j = 0; j < sizeof(ratios) / sizeof(ratios[0]); ++j) {
            geometry_case((JBSRect){-15, 20, sizes[i], sizes[i]}, zero,
                          ratios[j], (j % 2 == 0 ? 3 : sizes[i] * 2),
                          (JBSRect){-1e6, 1e6, -1, 1e6}, true);
        }
    }
}

static void randomized_geometry(void) {
    for (unsigned i = 0; i < 20000; ++i) {
        JBSRect bounds = {(unit() - .5) * 4000, (unit() - .5) * 4000,
                          unit() * 4000, unit() * 4000};
        JBSInsets safe = {unit() * 1000, unit() * 1000,
                          unit() * 1000, unit() * 1000};
        JBSRect proposal = {(unit() - .5) * 20000, (unit() - .5) * 20000,
                            (unit() - .1) * 8000, (unit() - .1) * 8000};
        geometry_case(bounds, safe, (unit() - .5) * 8,
                      (unit() - .1) * 6000, proposal, true);
        /* Independent safe-area reference on ordinary finite coordinates. */
        double left = fmin(safe.left, bounds.w);
        double top = fmin(safe.top, bounds.h);
        double width = fmax(0, bounds.w - left - safe.right);
        double height = fmax(0, bounds.h - top - safe.bottom);
        JBSRect usable = JBSUsableRect(bounds, safe);
        CHECK(close_number(usable.x, bounds.x + left));
        CHECK(close_number(usable.y, bounds.y + top));
        CHECK(close_number(usable.w, width));
        CHECK(close_number(usable.h, height));
    }
}

static double edge_number(void) {
    static const double values[] = {
        NAN, INFINITY, -INFINITY, DBL_MAX, -DBL_MAX,
        DBL_MAX / 2, -DBL_MAX / 2, DBL_MIN, -DBL_MIN,
        0x1p-1074, -0x1p-1074, 0, -0.0, 1, -1, 180, 360,
        1e100, -1e100, 1e-100, -1e-100, 1e6, -1e6
    };
    return values[random64() % (sizeof(values) / sizeof(values[0]))];
}

static void adversarial_geometry(void) {
    for (unsigned i = 0; i < 15000; ++i) {
        /* Explicit temporaries keep PRNG call ordering portable under C11. */
        JBSRect bounds;
        bounds.x = edge_number(); bounds.y = edge_number();
        bounds.w = edge_number(); bounds.h = edge_number();
        JBSInsets safe;
        safe.top = edge_number(); safe.left = edge_number();
        safe.bottom = edge_number(); safe.right = edge_number();
        JBSRect proposed;
        proposed.x = edge_number(); proposed.y = edge_number();
        proposed.w = edge_number(); proposed.h = edge_number();
        double ratio = edge_number();
        double divider = edge_number();
        geometry_case(bounds, safe, ratio, divider, proposed, false);
    }
}

static void session_tests(void) {
    JBSSession s; JBSSessionInit(&s);
    CHECK(s.state == JBSSessionIdle && s.generation == 0);
    CHECK(JBSSessionBeginStart(NULL) == 0);
    CHECK(!JBSSessionIsCurrent(NULL, 1));
    CHECK(!JBSSessionCompleteStart(NULL, 1, true));
    CHECK(!JBSSessionBeginStop(NULL, 1));
    CHECK(!JBSSessionCompleteStop(NULL, 1));
    for (unsigned i=0; i<10000; ++i) {
        uint64_t old=s.generation;
        uint64_t token=JBSSessionBeginStart(&s); ++state_steps;
        CHECK(token==old+1 && s.state==JBSSessionStarting);
        CHECK(JBSSessionBeginStart(&s)==0);
        CHECK(!JBSSessionCompleteStart(&s,old,true));
        CHECK(!JBSSessionCompleteStop(&s,token));
        if (i%3==0) {
            CHECK(JBSSessionCompleteStart(&s,token,false)); ++state_steps;
            CHECK(s.state==JBSSessionIdle);
            CHECK(!JBSSessionIsCurrent(&s,token));
        } else {
            if (i%3==1) {
                CHECK(JBSSessionCompleteStart(&s,token,true)); ++state_steps;
                CHECK(s.state==JBSSessionActive);
                CHECK(!JBSSessionCompleteStart(&s,token,true));
            }
            CHECK(JBSSessionBeginStop(&s,token)); ++state_steps;
            CHECK(s.state==JBSSessionStopping);
            CHECK(!JBSSessionBeginStop(&s,token));
            CHECK(!JBSSessionCompleteStart(&s,token,true));
            CHECK(JBSSessionBeginStart(&s)==0);
            CHECK(JBSSessionCompleteStop(&s,token)); ++state_steps;
            CHECK(s.state==JBSSessionIdle);
        }
        CHECK(!JBSSessionCompleteStart(&s,token,true));
        CHECK(!JBSSessionBeginStop(&s,token));
        CHECK(!JBSSessionCompleteStop(&s,token));
    }
    s.generation=UINT64_MAX-1;
    uint64_t last=JBSSessionBeginStart(&s);
    CHECK(last==UINT64_MAX);
    CHECK(JBSSessionBeginStop(&s,last));
    CHECK(JBSSessionCompleteStop(&s,last));
    CHECK(JBSSessionBeginStart(&s)==0);
    CHECK(s.generation==UINT64_MAX && s.state==JBSSessionIdle);
}

int main(void) {
    directed_geometry(); randomized_geometry(); adversarial_geometry();
    session_tests();
    printf("PASS checks=%" PRIu64 " geometry_cases=%u state_steps=%u\n",
           checks, geometry_cases, state_steps);
    puts("Scope: portable geometry and logical session guard only. No iOS runtime testing.");
    return 0;
}
