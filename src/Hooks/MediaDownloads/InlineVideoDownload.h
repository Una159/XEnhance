#import <UIKit/UIKit.h>

// Called after the user's hidden actions have been removed.
void NFBInsertVideoRowAction(NSMutableArray* classes, id model);
void NFBRestoreInlineVideoDownload(UIView* row);
void NFBUpdateInlineVideoDownload(UIView* row);
void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView);
NSArray* NFBDownloadableMediaFromStatus(id status);
NSString* NFBPluginDownloadItemTitle(void);
BOOL NFBContainsPluginDownloadItem(NSArray* items);
