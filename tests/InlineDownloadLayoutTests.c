#include "Hooks/MediaDownloads/InlineDownloadLayout.h"
#include <assert.h>
#include <stdio.h>

int main(void) {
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
    const NFBInlineRect packed[] = {{0,0,60,40},{60,0,60,40},{120,0,60,40},{180,0,60,40},{240,0,60,40}};
    NFBInlineRect expanded[6];
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,4,expanded));
    assert(fabs(expanded[4].x - 200) < .5 && expanded[5].x >= 250);
    for (size_t i=0;i<6;i++) {
        assert(expanded[i].x >= 0 && expanded[i].x+expanded[i].width <= 300);
        for(size_t j=i+1;j<6;j++) assert(!NFBInlineRectIntersects(expanded[i],expanded[j]));
    }
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,1,expanded));
    assert(fabs(expanded[1].x - 50) < .5);
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,160,40},packed,5,4,expanded));
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,6,expanded));
    // Packed iPhone action bar: reply, repost, like, analytics, bookmark, share.
    // No 32pt gap exists, so the planner must create a seventh slot.
    const NFBInlineRect six[] = {{0,0,60,32},{60,0,60,32},{120,0,60,32},
        {180,0,60,32},{240,0,60,32},{300,0,60,32}};
    NFBInlineRect seven[7];
    assert(!NFBFindInlineDownloadSlot((NFBInlineRect){0,0,360,32},six,6,16,false,&out));
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,360,32},six,6,5,seven));
    assert(seven[5].width > 50 && seven[5].x < seven[6].x);
    for (size_t i=0;i<7;i++) for(size_t j=i+1;j<7;j++)
        assert(!NFBInlineRectIntersects(seven[i],seven[j]));
    // RTL physical order: share first, plugin immediately after it.
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,360,32},six,6,1,seven));
    assert(seven[0].x < seven[1].x && seven[1].x < seven[2].x);
    const NFBInlineRect wide[] = {{0,0,90,40},{90,0,90,40},{180,0,90,40},{270,0,90,40}};
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,360,40},wide,4,3,seven));
    for(size_t i=0;i<5;i++) for(size_t j=i+1;j<5;j++)
        assert(!NFBInlineRectIntersects(seven[i],seven[j]));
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
    puts("Inline download layout tests passed.");
}
