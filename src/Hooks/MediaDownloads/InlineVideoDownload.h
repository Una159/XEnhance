#import <UIKit/UIKit.h>

// Called after the user's hidden actions have been removed.
void NFBInsertVideoRowAction(NSMutableArray* classes, id model);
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
