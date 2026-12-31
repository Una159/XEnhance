#pragma once
#include <math.h>
#include <stdbool.h>
#include <stddef.h>

// Keep symbol sizes finite and within the supported icon size range.
static inline bool NFBInlineSymbolSizeFits(double width, double height) {
    return isfinite(width) && isfinite(height) && width >= 8 && height >= 8 && width <= 40 && height <= 40;
}

// Missing anchors use count. Work in the host's logical action order.
static inline bool NFBInlineInsertionIndex(size_t count, size_t bookmark, size_t share, size_t* index) {
    if (!index || (share >= count && bookmark >= count))
        return false;
    if (share >= count)
        *index = bookmark + 1;
    else
        *index = share + (bookmark < count && bookmark > share);
    return true;
}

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

// Compact rows can be only an icon tall. Keep the new frame inside the
// visible strip, while preserving native padding outside that strip.
static inline bool NFBInlineVerticalFit(NFBInlineRect bounds, NFBInlineRect item) {
    const double mid = item.y + item.height / 2;
    // Focal posts center a 37pt button in a 22pt strip, rounded to display pixels.
    const double extra = (item.height - bounds.height) / 2;
    const bool centered = extra > 0 && extra <= 8 && fabs(mid - (bounds.y + bounds.height / 2)) <= 0.5;
    const double padding = centered ? fmax(6.001, extra + 0.501) : 6.001;
    return mid >= bounds.y && mid <= bounds.y + bounds.height &&
           item.y >= bounds.y - padding && item.y + item.height <= bounds.y + bounds.height + padding;
}

// Fit the plugin's own action next to an already measured native action.
// Only use existing empty space: native hit regions stay exactly where they are.
static inline bool NFBFindAdjacentDownloadSlot(NFBInlineRect bounds, const NFBInlineRect* occupied,
                                               size_t count, NFBInlineRect anchor, bool rtl,
                                               NFBInlineRect* result) {
    if (!result || !occupied || !count || count > 12 || !NFBInlineRectValid(bounds) ||
        !NFBInlineRectValid(anchor) || bounds.width < 32 || bounds.height < 18 ||
        bounds.width > 2000 || !NFBInlineRectIntersects(bounds, anchor) ||
        !NFBInlineVerticalFit(bounds, anchor))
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

// Plan a row with one additional plugin-owned action. The insertion index
// is physical left-to-right. Preserve existing action dimensions and order;
// distribute only proven spare width, never scale a native touch region or label.
static inline bool NFBPlanExpandedActions(NFBInlineRect bounds, const NFBInlineRect* actions,
                                          size_t count, size_t insertion, NFBInlineRect* output) {
    if (!output || !actions || !NFBInlineRectValid(bounds) || count < 2 || count > 12 ||
        insertion > count || bounds.height < 18 || bounds.width > 2000)
        return false;
    // Count existing outer padding only at the edges where it was measured.
    if (!NFBInlineRectValid(actions[0]) || !NFBInlineRectValid(actions[count - 1]))
        return false;
    const double leftPad = fmax(0, bounds.x - actions[0].x);
    const double rightPad = fmax(0, actions[count - 1].x + actions[count - 1].width -
                                        (bounds.x + bounds.width));
    if (leftPad > 6.001 || rightPad > 6.001 || (leftPad && !insertion) ||
        (rightPad && insertion == count))
        return false;
    const double buttonWidth = 44;
    double total = buttonWidth;
    double buttonHeight = fmin(44, bounds.height);
    const double centerY = actions[0].y + actions[0].height / 2;
    for (size_t i = 0; i < count; ++i) {
        const NFBInlineRect native = actions[i];
        if (!NFBInlineRectValid(native) || !NFBInlineVerticalFit(bounds, native) ||
            !NFBInlineRectIntersects(bounds, native) ||
            fabs(native.y + native.height / 2 - centerY) > 12 ||
            (i && native.x < actions[i - 1].x + actions[i - 1].width))
            return false;
        total += native.width;
        buttonHeight = fmin(buttonHeight, native.height);
    }
    // Reflow is not permission to shrink original hit targets. If the user
    // elects to remove an action, remeasure the resulting row separately.
    const double freeWidth = bounds.width + leftPad + rightPad - total;
    if (buttonHeight < 18 || freeWidth < 0.5 * count)
        return false;
    const double gap = freeWidth / count;
    double cursor = bounds.x - leftPad;
    for (size_t i = 0; i <= count; ++i) {
        if (i == insertion) {
            const double y = fmin(fmax(centerY - buttonHeight / 2, bounds.y),
                                  bounds.y + bounds.height - buttonHeight);
            output[i] = (NFBInlineRect){cursor, y, buttonWidth, buttonHeight};
        } else {
            const NFBInlineRect native = actions[i < insertion ? i : i - 1];
            output[i] = (NFBInlineRect){cursor, native.y, native.width, native.height};
        }
        cursor += output[i].width + gap;
    }
    return true;
}
