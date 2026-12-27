#pragma once
#include <math.h>
#include <stdbool.h>
#include <stddef.h>

typedef struct {
    double x, y, width, height;
} NFBInlineRect;

static inline bool NFBInlineRectValid(NFBInlineRect r) {
    return isfinite(r.x) && isfinite(r.y) && isfinite(r.width) &&
           isfinite(r.height) && r.width > 0 && r.height > 0;
}
static inline bool NFBInlineRectIntersects(NFBInlineRect a, NFBInlineRect b) {
    return NFBInlineRectValid(a) && NFBInlineRectValid(b) && a.x < b.x + b.width &&
           b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
}

// Prefer a 44pt hit area, never smaller than 32pt. Search the whole actual
// row on either side of the existing actions, rather than requiring a
// specific private share-button class or an empty slot next to it.
static inline bool NFBFindInlineDownloadSlot(NFBInlineRect bounds, const NFBInlineRect* occupied,
                                             size_t count, double centerY, bool leftTrailing,
                                             NFBInlineRect* result) {
    if (!result || !NFBInlineRectValid(bounds) || !isfinite(centerY) ||
        bounds.width < 32 || bounds.height < 24 || bounds.width > 2000)
        return false;
    const double height = fmin(44, bounds.height);
    const double y = fmin(fmax(centerY - height / 2, bounds.y), bounds.y + bounds.height - height);
    for (int width = 44; width >= 32; --width) {
        if (width > bounds.width)
            continue;
        const int maxOffset = (int)floor(bounds.width - width);
        for (int offset = 0; offset <= maxOffset; ++offset) {
            const double x = leftTrailing ? bounds.x + offset : bounds.x + bounds.width - width - offset;
            NFBInlineRect candidate = {x, y, width, height};
            bool free = true;
            for (size_t i = 0; i < count; ++i) {
                if (NFBInlineRectIntersects(candidate, occupied[i])) {
                    free = false;
                    break;
                }
            }
            if (free) {
                *result = candidate;
                return true;
            }
        }
    }
    return false;
}

// Fit the plugin's own action next to an already measured native action.
// Only use existing empty space: native hit regions stay exactly where they are.
static inline bool NFBFindAdjacentDownloadSlot(NFBInlineRect bounds, const NFBInlineRect* occupied,
                                               size_t count, NFBInlineRect anchor, bool rtl,
                                               NFBInlineRect* result) {
    if (!result || !occupied || !count || count > 12 || !NFBInlineRectValid(bounds) ||
        !NFBInlineRectValid(anchor) || bounds.width < 32 || bounds.height < 24 ||
        bounds.width > 2000 || !NFBInlineRectIntersects(bounds, anchor))
        return false;
    for (size_t i = 0; i < count; ++i)
        if (!NFBInlineRectValid(occupied[i]))
            return false;
    const double height = fmin(44, bounds.height);
    const double centerY = anchor.y + anchor.height / 2;
    const double y = fmin(fmax(centerY - height / 2, bounds.y), bounds.y + bounds.height - height);
    // Keep the action adjacent to share, on its inward side. Never search an
    // unrelated region of the row or put the control on a text drawing layer.
    for (int width = 44; width >= 32; --width) {
        for (int offset = 1; offset <= 12; ++offset) {
            const double x = rtl ? anchor.x + anchor.width + offset : anchor.x - width - offset;
            NFBInlineRect candidate = {x, y, width, height};
            if (x < bounds.x || x + width > bounds.x + bounds.width ||
                NFBInlineRectIntersects(candidate, anchor))
                continue;
            bool free = true;
            for (size_t i = 0; i < count; ++i) {
                if (NFBInlineRectIntersects(candidate, occupied[i])) {
                    free = false;
                    break;
                }
            }
            if (free) {
                *result = candidate;
                return true;
            }
        }
    }
    return false;
}

// Plan a non-overlapping row with one additional action before the share
// button (index is in physical left-to-right order). Preserve native order.
static inline bool NFBPlanExpandedActions(NFBInlineRect bounds, const NFBInlineRect* actions,
                                          size_t count, size_t insertion, NFBInlineRect* output) {
    if (!output || !actions || !NFBInlineRectValid(bounds) || count < 2 || count > 12 ||
        insertion > count || bounds.height < 24)
        return false;
    const double width = bounds.width / (count + 1);
    if (width < 28)
        return false;
    for (size_t i = 0; i < count; ++i) {
        if (!NFBInlineRectValid(actions[i]))
            return false;
        // Existing action widths are not reserved space. They may include
        // wide touch regions or count labels. The expanded layout allocates
        // an independent slot and scales only if its content exceeds it.
        if (fabs((actions[i].y + actions[i].height / 2) - (actions[0].y + actions[0].height / 2)) > 12)
            return false;
        if (i && actions[i].x < actions[i - 1].x)
            return false;
    }
    for (size_t i = 0; i <= count; ++i) {
        const double x = bounds.x + width * i;
        const double usable = width - 0.5; // half-point separation avoids fractional-pixel overlap
        if (i == insertion) {
            double height = fmin(44, bounds.height);
            output[i] = (NFBInlineRect){x + .25, bounds.y + (bounds.height - height) / 2, usable, height};
        } else {
            NFBInlineRect native = actions[i < insertion ? i : i - 1];
            double w = fmin(native.width, usable);
            double scale = w / native.width;
            double h = fmin(bounds.height, native.height * scale);
            double center = fmin(fmax(native.y + native.height / 2, bounds.y + h / 2),
                                 bounds.y + bounds.height - h / 2);
            output[i] = (NFBInlineRect){x + (width - w) / 2, center - h / 2, w, h};
        }
    }
    return true;
}
