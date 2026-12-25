#import <UIKit/UIKit.h>

// Return YES only when a visible native video download control was handled.
BOOL NFBHandleNativeInlineDownload(UIView* row, UIView* button);
// Adds a separate inline download control when there is room and no native one.
void NFBUpdateInlineVideoDownload(UIView* row);
// Find an existing host download action by its localized title.
NSInteger NFBExistingDownloadItemIndex(NSArray* items);
NSString* NFBDownloadItemTitle(id item);
