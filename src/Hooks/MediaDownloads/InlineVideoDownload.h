#import <UIKit/UIKit.h>

// A separate control; host-native controls and actions are never intercepted.
void NFBUpdateInlineVideoDownload(UIView* row);
void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView);
NSArray* NFBDownloadableMediaFromStatus(id status);
NSString* NFBPluginDownloadItemTitle(void);
BOOL NFBContainsPluginDownloadItem(NSArray* items);
