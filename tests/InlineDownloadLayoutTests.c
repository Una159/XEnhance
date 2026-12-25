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
    assert(expanded[4].x == 200 && expanded[5].x >= 250);
    for (size_t i=0;i<6;i++) {
        assert(expanded[i].x >= 0 && expanded[i].x+expanded[i].width <= 300);
        for(size_t j=i+1;j<6;j++) assert(!NFBInlineRectIntersects(expanded[i],expanded[j]));
    }
    assert(NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,1,expanded));
    assert(expanded[1].x == 50);
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,180,40},packed,5,4,expanded));
    assert(!NFBPlanExpandedActions((NFBInlineRect){0,0,300,40},packed,5,6,expanded));
    puts("Inline download layout tests passed.");
}
