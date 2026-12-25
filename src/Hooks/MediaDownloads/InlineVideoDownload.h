#import <UIKit/UIKit.h>

// A separate control; host-native controls and actions are never intercepted.
void NFBRestoreInlineVideoDownload(UIView* row);
void NFBUpdateInlineVideoDownload(UIView* row);
void NFBUpdateFullscreenVideoDownload(UIView* controls);
void NFBUpdateFullscreenPrimaryMenu(UIView* bottomBar);
void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView);
NSArray* NFBDownloadableMediaFromStatus(id status);
NSString* NFBPluginDownloadItemTitle(void);
BOOL NFBContainsPluginDownloadItem(NSArray* items);

NSString* NFBDownloadEntryDiagnostics(void);
