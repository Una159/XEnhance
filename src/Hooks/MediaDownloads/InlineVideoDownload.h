#import <UIKit/UIKit.h>

// A separate control; host-native controls and actions are never intercepted.
void NFBRestoreInlineVideoDownload(UIView* row);
void NFBUpdateInlineVideoDownload(UIView* row);
void NFBUpdateFullscreenVideoDownload(UIView* controls);
void NFBUpdateFullscreenPrimaryMenu(UIView* bottomBar);
void NFBUpdateImmersiveCardDownload(UIView* card);
void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView);
NSArray* NFBDownloadableMediaFromStatus(id status);
NSString* NFBPluginDownloadItemTitle(void);
BOOL NFBContainsPluginDownloadItem(NSArray* items);

// Manual visual debugging only.
NSString* NFBInspectTarget(UIView* selected);
NSDictionary* NFBVisualDebugEvidence(UIView* selected);
dispatch_block_t NFBPreviewTarget(UIView* selected, NSString** message);
BOOL NFBVisualPreviewCurrent(UIView* selected);
