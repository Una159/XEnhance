#import "MediaDownloads.h"
#import "InlineVideoDownload.h"

%hook AVURLAsset
- (id)initWithURL:(NSURL*)url options:(NSDictionary*)options {
    CaptureVoiceURL(url, @"AVURLAsset");
    return %orig;
}
%end

// AVAudioPlayer is covered as well as AVURLAsset because the Chat stack no
// longer has to build an AVPlayer to play a short local note.
%hook AVAudioPlayer
- (id)initWithContentsOfURL:(NSURL*)url error:(NSError**)outError {
    CaptureVoiceURL(url, @"AVAudioPlayer");
    return %orig;
}
- (id)initWithContentsOfURL:(NSURL*)url
               fileTypeHint:(NSString*)utiString
                      error:(NSError**)outError {
    CaptureVoiceURL(url, @"AVAudioPlayer/fileTypeHint");
    return %orig;
}
%end

%hook _TtC6ChatUI26MessageAttachmentAudioView

- (void)layoutSubviews {
    %orig;

    if (![BHTSettings boolForKey:@"download_voice_messages"] ||
        VoiceDownloadLongPressRecognizer(self) != nil) {
        return;
    }

    UILongPressGestureRecognizer* longPress = [[UILongPressGestureRecognizer alloc]
        initWithTarget:self
                action:@selector(nfb_handleVoiceDownloadLongPress:)];
    longPress.minimumPressDuration = 0.5;
    longPress.numberOfTouchesRequired = 2;
    longPress.cancelsTouchesInView = NO;

    [self addGestureRecognizer:longPress];
    SetVoiceDownloadLongPressRecognizer(self, longPress);
}

// The view overrides -gestureRecognizerShouldBegin: for its own waveform pan
// gesture, and UIKit routes that override through for *every* recognizer
// attached to the view -- ours included. Without this passthrough the long
// press installs cleanly and then never begins.
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer*)gestureRecognizer {
    if (gestureRecognizer == VoiceDownloadLongPressRecognizer(self)) {
        return YES;
    }
    return %orig;
}

%new
- (void)nfb_handleVoiceDownloadLongPress:(UILongPressGestureRecognizer*)recognizer {
    if (recognizer.state != UIGestureRecognizerStateBegan) {
        return;
    }

    NSURL* voiceURL = nfbLastCapturedVoiceURL;
    if (voiceURL == nil) {
        return;
    }

    TFNActionItem* downloadItem = [objc_getClass("TFNActionItem")
        actionItemWithTitle:[[BHTBundle sharedBundle]
                                localizedStringForKey:@"DOWNLOAD_ACTIVITY_VIEW_LABEL"]
                  imageName:@"arrow_down_circle_stroke"
                     action:^{
                         DownloadVoiceMessage(voiceURL);
                     }];

    TFNMenuSheetViewController* sheet = [[objc_getClass("TFNMenuSheetViewController") alloc]
        initWithActionItems:@[downloadItem]];

    [sheet tfnPresentedCustomPresentFromViewController:topMostController()
                                              animated:YES
                                            completion:nil];
}

%end

// MARK: - Save tweet as an image

%hook TTAStatusInlineShareButton
- (void)didLongPressActionButton:(UILongPressGestureRecognizer*)gestureRecognizer {
    if ([BHTSettings boolForKey:@"tweet_to_image"]) {
        if (gestureRecognizer.state == UIGestureRecognizerStateBegan) {
            UIView* statusView = self.superview;
            while (statusView && ![statusView respondsToSelector:@selector(eventHandler)]) {
                statusView = statusView.superview;
            }

            UIView* tweetView = nil;
            id eventHandler = [(T1StandardStatusView*)statusView eventHandler];
            if ([eventHandler isKindOfClass:UIView.class]) {
                tweetView = eventHandler;
            }

            if (tweetView == nil) {
                UIView* ancestor = self.superview;
                while (ancestor && ![ancestor isKindOfClass:UITableViewCell.class] &&
                       ![ancestor isKindOfClass:UICollectionViewCell.class]) {
                    ancestor = ancestor.superview;
                }
                tweetView = ancestor;
            }

            if (tweetView == nil) {
                return %orig;
            }

            UIImage* tweetImage = imageFromView(tweetView);
            NSData* pngData = UIImagePNGRepresentation(tweetImage);
            NSURL* pngURL = [[NSURL fileURLWithPath:NSTemporaryDirectory()]
                URLByAppendingPathComponent:[NSString
                                                stringWithFormat:@"%@.png", [[NSUUID UUID] UUIDString]]];
            [pngData writeToURL:pngURL atomically:YES];
            [BHTManager showSaveVC:pngURL fromSourceView:self];
            return;
        }
    }
    return %orig;
}
%end

// MARK: - Inline video download

%hook TTAStatusInlineActionsView
- (void)layoutSubviews {
    NFBRestoreInlineVideoDownload(self);
    %orig;
    NFBUpdateInlineVideoDownload(self);
}
- (void)didMoveToWindow {
    %orig;
    NFBUpdateInlineVideoDownload(self);
}
%end

%hook T1StatusInlineActionsView
- (void)layoutSubviews {
    NFBRestoreInlineVideoDownload(self);
    %orig;
    NFBUpdateInlineVideoDownload(self);
}
- (void)didMoveToWindow {
    %orig;
    NFBUpdateInlineVideoDownload(self);
}
%end

%hook T1StandardStatusView
- (void)layoutSubviews {
    %orig;
    NFBUpdateVisibleStatusInlineVideoDownload(self);
}
%end

%hook T1TweetDetailsFocalStatusView
- (void)layoutSubviews {
    %orig;
    NFBUpdateVisibleStatusInlineVideoDownload(self);
}
%end

%hook T1ConversationFocalStatusView
- (void)layoutSubviews {
    %orig;
    NFBUpdateVisibleStatusInlineVideoDownload(self);
}
%end

// MARK: - Tweet video download

// _t1_actionItemsForStatus:... is a category method on UIViewController, so the
// hook has to land on the base class to cover every share/action sheet.
%hook UIViewController
- (NSArray*)_t1_actionItemsForStatus:(__unsafe_unretained id)status
                             account:(__unsafe_unretained id)account
                     shareableEntity:(__unsafe_unretained id)shareableEntity
                           entityURL:(__unsafe_unretained id)entityURL
                              source:(__unsafe_unretained id)source
                             options:(NSUInteger)options
                     scribeComponent:(__unsafe_unretained id)scribeComponent
                           doneBlock:(__unsafe_unretained id)doneBlock {
    NSArray* origItems = %orig;

    if (![BHTSettings boolForKey:@"download_videos"] ||
        NFBContainsPluginDownloadItem(origItems)) {
        return origItems;
    }

    // Some full-screen shares supply only the selected media entity. Do not
    // borrow a different post when the provided status is known but empty.
    NSArray* mediaEntities = NFBDownloadableMediaFromStatus(status ?: shareableEntity);
    if (!mediaEntities.count)
        return origItems;

    static char downloaderKey;
    DownloadInlineButton* downloader = objc_getAssociatedObject(self, &downloaderKey);
    if (!downloader) {
        downloader = [%c(DownloadInlineButton) new];
        objc_setAssociatedObject(self, &downloaderKey, downloader, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    TFNActionItem* downloadItem = [%c(TFNActionItem)
        actionItemWithTitle:NFBPluginDownloadItemTitle()
                  imageName:@"arrow_down_circle_stroke"
                     action:^{
                         [downloader presentDownloadOptionsForMediaEntities:mediaEntities];
                     }];

    NSMutableArray* newItems = origItems ? [origItems mutableCopy] : [NSMutableArray array];
    // Preserve every native item, including the original download action
    // and its access checks. Our independent entry can be used on crowded rows.
    if (downloadItem)
        [newItems insertObject:downloadItem atIndex:0];
    return newItems;
}
%end

// Swift runtime name for T1TwitterSwift.ImmersiveActionsStackView.
%hook _TtC14T1TwitterSwift25ImmersiveActionsStackView
- (void)layoutSubviews {
    NFBRestoreInlineVideoDownload((UIView*)self);
    %orig;
    NFBUpdateInlineVideoDownload((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBUpdateInlineVideoDownload((UIView*)self);
}
%end

// A full-screen gesture surface may win hit testing over the action stack.
// Preserve every other hit, including sheets, controls and playback gestures.
%hook _TtC14T1TwitterSwift17ImmersiveCardView
- (UIView*)hitTest:(CGPoint)point withEvent:(UIEvent*)event {
    UIView* hit = %orig;
    UIView* card = (UIView*)self;
    if (!hit || !card.window || [hit isKindOfClass:UIControl.class]) return hit;
    NSString* name = NSStringFromClass(hit.class);
    BOOL gesture = [name hasPrefix:@"T1TwitterSwift.Immersive"] &&
                   ([name hasSuffix:@"ProfileSwipePluginView"] || [name hasSuffix:@"DoubleTapSkipPluginView"] ||
                    [name hasSuffix:@"DoubleTapLikePluginView"] || [name hasSuffix:@"HoldToPausePluginView"] ||
                    [name hasSuffix:@"LongPressSettingsPluginView"] || [name hasSuffix:@"LongPressFastForwardPluginView"]);
    if (!gesture && hit != card && ![name isEqualToString:@"T1TwitterSwift.ImmersiveActionsStackView"] &&
        ![name isEqualToString:@"T1TwitterSwift.ImmersiveEngagementActionsPluginView"]) return hit;
    for (UIView* bar in card.subviews) {
        if (![NSStringFromClass(bar.class) isEqualToString:@"T1TwitterSwift.ImmersiveEngagementActionsPluginView"] ||
            bar.hidden || bar.alpha <= .01 || !bar.userInteractionEnabled ||
            !CGRectContainsPoint(bar.bounds, [bar convertPoint:point fromView:card])) continue;
        for (UIView* row in bar.subviews) {
            if (![NSStringFromClass(row.class) isEqualToString:@"T1TwitterSwift.ImmersiveActionsStackView"] ||
                row.hidden || row.alpha <= .01 || !row.userInteractionEnabled) continue;
            for (UIView* view in row.subviews) {
                if (![view isKindOfClass:UIButton.class] || ![view.accessibilityIdentifier isEqualToString:@"XEnhance.InlineVideoDownload"] ||
                    view.hidden || view.alpha <= .01 || !view.userInteractionEnabled || !((UIButton*)view).enabled) continue;
                CGPoint local = [view convertPoint:point fromView:card];
                if (!CGRectContainsPoint(view.bounds, local)) continue;
                UIView* target = [view hitTest:local withEvent:event];
                if (target == view || (target.superview == view && [target.accessibilityIdentifier isEqualToString:@"XEnhance.DownloadMenuTrigger"]))
                    return target;
            }
        }
    }
    return hit;
}
%end
