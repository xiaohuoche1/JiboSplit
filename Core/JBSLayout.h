#ifndef JBS_LAYOUT_H
#define JBS_LAYOUT_H

#include <float.h>
#include <math.h>
#include <stdbool.h>

/* Portable C11 geometry. No UIKit, allocation, global state, or runtime hooks.
 * Coordinates are in the caller's units. Safe insets are applied inside bounds.
 * Invalid bounds coordinates become zero; invalid/negative dimensions and
 * insets become zero. Insets consume left/top first, then right/bottom.
 * At extreme finite coordinates, extents shrink to keep endpoints finite.
 */
typedef struct { double x, y, w, h; } JBSRect;
typedef struct { double top, left, bottom, right; } JBSInsets;
typedef struct { JBSRect first, second, divider; } JBSLayout;

/* Invalid endpoints become zero, then endpoints are ordered. NaN values select
 * the lower endpoint; +/- infinity saturates. Every result is finite. */
static inline double JBSClamp(double value, double lower, double upper) {
    if (!isfinite(lower)) lower = 0.0;
    if (!isfinite(upper)) upper = 0.0;
    if (lower > upper) {
        double temporary = lower; lower = upper; upper = temporary;
    }
    if (isnan(value) || value < lower) return lower;
    return value > upper ? upper : value;
}

/* Checks components, NOT positivity or containment. */
static inline bool JBSFiniteRect(JBSRect rect) {
    return isfinite(rect.x) && isfinite(rect.y) &&
           isfinite(rect.w) && isfinite(rect.h);
}

static inline double jbs_layout_nonnegative(double value) {
    return isfinite(value) && value > 0.0 ? value : 0.0;
}

static inline JBSRect jbs_layout_normalize(JBSRect rect) {
    if (!isfinite(rect.x)) rect.x = 0.0;
    if (!isfinite(rect.y)) rect.y = 0.0;
    rect.w = jbs_layout_nonnegative(rect.w);
    rect.h = jbs_layout_nonnegative(rect.h);
    if (rect.x > 0.0) rect.w = fmin(rect.w, DBL_MAX - rect.x);
    if (rect.y > 0.0) rect.h = fmin(rect.h, DBL_MAX - rect.y);
    return rect;
}

/* Public so adapters can use exactly the same safe-area policy as the layout.
 * Oversized insets yield an empty, finite rectangle, never negative sizes. */
static inline JBSRect JBSUsableRect(JBSRect bounds, JBSInsets safe) {
    JBSRect rect = jbs_layout_normalize(bounds);
    double left = fmin(jbs_layout_nonnegative(safe.left), rect.w);
    double top = fmin(jbs_layout_nonnegative(safe.top), rect.h);
    rect.x += left;
    rect.y += top;
    rect.w -= left;
    rect.h -= top;
    rect.w -= fmin(jbs_layout_nonnegative(safe.right), rect.w);
    rect.h -= fmin(jbs_layout_nonnegative(safe.bottom), rect.h);
    return jbs_layout_normalize(rect);
}

/* ratio is the first pane's share of the height AFTER the divider is removed.
 * NaN ratio defaults to .5; all other ratios clamp to [.25, .75].
 * Invalid/negative divider height becomes zero, oversized finite height fills
 * the usable area. Empty/tiny areas are valid; panes may be zero-sized. */
static inline JBSLayout JBSSplitLayout(JBSRect bounds, JBSInsets safe,
                                      double ratio, double dividerHeight) {
    JBSRect area = JBSUsableRect(bounds, safe);
    ratio = isnan(ratio) ? 0.5 : JBSClamp(ratio, 0.25, 0.75);
    double divider = fmin(jbs_layout_nonnegative(dividerHeight), area.h);
    double remaining = area.h - divider;
    double first = remaining * ratio;
    double second = remaining - first;
    /* Add monotonically from the top; do not sum two potentially huge offsets. */
    JBSLayout result;
    result.first = jbs_layout_normalize((JBSRect){area.x, area.y, area.w, first});
    result.divider = jbs_layout_normalize((JBSRect){area.x, area.y + first,
                                                  area.w, divider});
    result.second = jbs_layout_normalize((JBSRect){area.x,
                          result.divider.y + result.divider.h, area.w, second});
    return result;
}

/* Keeps the entire floating rectangle inside the usable area. The normal
 * minimum is 180x180, reduced independently to fit smaller/empty areas.
 * Invalid size components use that minimum; invalid positions use the usable
 * origin. Finite offscreen positions and finite oversized sizes are clamped.
 * With coordinates near DBL_MAX, representational precision can reduce size;
 * no minimum in physical pixels is possible at that floating-point scale. */
static inline JBSRect JBSFloatingRect(JBSRect bounds, JBSInsets safe,
                                     JBSRect proposed) {
    JBSRect area = JBSUsableRect(bounds, safe);
    double minWidth = fmin(180.0, area.w);
    double minHeight = fmin(180.0, area.h);
    double width = JBSClamp(isfinite(proposed.w) ? proposed.w : minWidth,
                            minWidth, area.w);
    double height = JBSClamp(isfinite(proposed.h) ? proposed.h : minHeight,
                             minHeight, area.h);
    double x = isfinite(proposed.x) ? proposed.x : area.x;
    double y = isfinite(proposed.y) ? proposed.y : area.y;
    x = JBSClamp(x, area.x, area.x + (area.w - width));
    y = JBSClamp(y, area.y, area.y + (area.h - height));
    return jbs_layout_normalize((JBSRect){x, y, width, height});
}

#endif /* JBS_LAYOUT_H */
