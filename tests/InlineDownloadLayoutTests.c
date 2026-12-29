#include "Hooks/MediaDownloads/InlineDownloadLayout.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
    assert(NFBInlineSymbolSizeFits(19, 19));
    assert(NFBInlineSymbolSizeFits(8, 40));
    assert(!NFBInlineSymbolSizeFits(0, 0));
    assert(!NFBInlineSymbolSizeFits(20, 41));
    assert(!NFBInlineSymbolSizeFits(NAN, 19));
    assert(!NFBInlineSymbolSizeFits(19, INFINITY));
    size_t slot = 0;
    assert(NFBInlineInsertionIndex(5, 3, 4, &slot) && slot == 4);
    assert(NFBInlineInsertionIndex(5, 1, 0, &slot) && slot == 1);
    assert(NFBInlineInsertionIndex(4, 4, 3, &slot) && slot == 3);
    assert(NFBInlineInsertionIndex(4, 3, 4, &slot) && slot == 4);
    assert(!NFBInlineInsertionIndex(3, 3, 3, &slot));
    assert(!NFBInlineInsertionIndex(0, 0, 0, &slot));
    const NFBInlineRect row = {0, 0, 320, 40};
    NFBInlineRect out = {0};
    const NFBInlineRect actions[] = {{0,0,44,40},{64,0,44,40},{128,0,44,40},{192,0,44,40},{276,0,44,40}};
    assert(NFBFindInlineDownloadSlot(row, actions, 5, 20, false, &out));
    assert(out.x >= 236 && out.x + out.width <= 276 && out.width >= 32);
    for (size_t i=0;i<5;i++) assert(!NFBInlineRectIntersects(out,actions[i]));
    const NFBInlineRect leftGap[] = {{44,0,276,40}};
    assert(NFBFindInlineDownloadSlot(row,leftGap,1,20,true,&out));
    assert(out.x==0 && out.width==44);
    const NFBInlineRect crowded[] = {{0,0,80,40},{80,0,80,40},{160,0,80,40},{240,0,80,40}};
    assert(!NFBFindInlineDownloadSlot(row,crowded,4,20,false,&out));
    assert(!NFBFindInlineDownloadSlot((NFBInlineRect){0,0,30,40},NULL,0,20,false,&out));
    assert(!NFBFindInlineDownloadSlot((NFBInlineRect){0,0,320,20},NULL,0,20,false,&out));
    // The existing packed full-width row has no safe sixth slot.
    const NFBInlineRect packed[] = {{0,0,60,40},{60,0,60,40},{120,0,60,40},{180,0,60,40},{240,0,60,40}};
    NFBInlineRect expanded[6];
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,3,expanded));
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,6,expanded));
    // Synthetic ordinary post row: roughly 366pt usable width in the provided
    // screenshot. Unlike a screenshot, real runtime rectangles must be measured.
    const NFBInlineRect ordinary[] = {{0,0,68,40},{96,0,68,40},{192,0,68,40},{285,0,44,40},{322,0,44,40}};
    // Use a valid disjoint input row with measured-like gaps.
    const NFBInlineRect five[] = {{0,0,68,40},{85,0,68,40},{170,0,68,40},{265,0,44,40},{322,0,44,40}};
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,366,40},ordinary,5,3,expanded));
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,366,40},five,5,3,expanded));
    assert(expanded[3].width == 44 && expanded[3].x < expanded[4].x);
    for (size_t i=0;i<6;i++) {
        assert(expanded[i].x >= 0 && expanded[i].x + expanded[i].width <= 366.001);
        for(size_t k=i+1;k<6;k++) assert(!NFBInlineRectIntersects(expanded[i],expanded[k]));
        if(i!=3) {
            const NFBInlineRect existing=five[i<3?i:i-1];
            assert(expanded[i].width==existing.width && expanded[i].height==existing.height &&
                expanded[i].y==existing.y);
        }
    }
    // RTL can supply the insertion position independently without reordering.
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,366,40},five,5,1,expanded));
    assert(expanded[0].x < expanded[1].x && expanded[1].x < expanded[2].x);
    // Existing packed six-action row: never manufacture a seventh by shrinking.
    const NFBInlineRect six[] = {{0,0,60,32},{60,0,60,32},{120,0,60,32},
        {180,0,60,32},{240,0,60,32},{300,0,60,32}};
    NFBInlineRect seven[7];
    assert(!NFBFindInlineDownloadSlot((NFBInlineRect){0,0,360,32},six,6,16,false,&out));
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,360,32},six,6,5,seven));
    // 440pt-wide, tall parent: align to the measured action center, not the
    // full background canvas center, without moving any existing actions.
    const NFBInlineRect post = {0, 0, 440, 112.333};
    const NFBInlineRect postActions[] = {{20,60,44,32},{90,60,44,32},{160,60,44,32},
        {230,60,44,32},{300,60,44,32},{390,60,40,32}};
    assert(NFBFindAdjacentDownloadSlot(post,postActions,6,postActions[5],false,&out));
    assert(out.width==44 && out.x==345 && fabs(out.y+out.height/2-76)<.01);
    for (size_t i=0;i<6;i++) assert(!NFBInlineRectIntersects(out,postActions[i]));
    assert(!NFBFindAdjacentDownloadSlot((NFBInlineRect){0,0,360,32},six,6,six[5],false,&out));
    const NFBInlineRect rtlActions[] = {{10,60,40,32},{106,60,44,32}};
    assert(NFBFindAdjacentDownloadSlot(post,rtlActions,2,rtlActions[0],true,&out));
    assert(out.x==51 && out.width==44);
    const NFBInlineRect shortRow = {0,0,440,20};
    assert(!NFBFindAdjacentDownloadSlot(shortRow,postActions,6,postActions[5],false,&out));
    // Compact row, measured bookmark and synthetic neighboring actions.
    const NFBInlineRect strip = {0,0,366.667,18.667};
    NFBInlineRect compact[] = {{-6,-4,68,24.667},{90,-4,68,24.667},
        {186,-4,68,24.667},{282,-4,30.667,24.667},{342,-4,30.667,24.667}};
    assert(!NFBFindAdjacentDownloadSlot(strip,compact,5,compact[4],false,&out));
    assert(NFBPlanExpandedActions(strip,compact,5,4,expanded));
    assert(expanded[4].y==0 && expanded[4].height==strip.height);
    assert(expanded[4].x>expanded[3].x && expanded[4].x<expanded[5].x);
    for(size_t i=0;i<6;i++) {
        for(size_t j=i+1;j<6;j++) assert(!NFBInlineRectIntersects(expanded[i],expanded[j]));
        if(i==4) continue;
        NFBInlineRect before=compact[i<4?i:i-1];
        assert(expanded[i].y==before.y && expanded[i].width==before.width &&
               expanded[i].height==before.height);
    }
    // Bookmark hidden, share shifts inward. No reflow needed.
    NFBInlineRect four[] = {{0,0,60,18.667},{100,0,60,18.667},
                             {200,0,60,18.667},{303,-4,30.667,24.667}};
    assert(NFBFindAdjacentDownloadSlot(strip,four,4,four[3],false,&out));
    assert(out.x>=260 && out.x+out.width<=303 && out.height==strip.height);
    assert(NFBPlanExpandedActions(strip,four,4,3,expanded));
    assert(NFBPlanExpandedActions(strip,compact,5,1,expanded));
    compact[3].y=-10;
    assert(!NFBPlanExpandedActions(strip,compact,5,4,expanded));
    compact[3].y=-4;
    NFBInlineRect tiny={0,0,366.667,17};
    assert(!NFBPlanExpandedActions(tiny,compact,5,4,expanded));
    assert(!NFBFindAdjacentDownloadSlot(tiny,four,4,four[3],false,&out));
    puts("Inline download layout tests passed.");
}
