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
    puts("Inline download layout tests passed.");
}
