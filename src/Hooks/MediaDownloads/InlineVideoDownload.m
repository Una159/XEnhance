#import "InlineVideoDownload.h"
#import "../HookHelpers.h"
#import "DownloadInlineButton.h"

static char NFBInlineDownloadButtonKey;
static char NFBInlineDownloadHandlerKey;

static id NFBObjectGetter(id object, NSString* name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector])
        return nil;
    NSMethodSignature* signature = [object methodSignatureForSelector:selector];
    if (!signature || signature.numberOfArguments != 2 || signature.methodReturnType[0] != '@')
        return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

// nil means the model is unknown; an empty array means it was resolved but has
// no downloadable video. Never borrow media from an adjacent reused cell.
static NSArray* NFBVideoMedia(NSArray* media) {
    if (![media isKindOfClass:NSArray.class])
        return nil;
    NSMutableArray* result = [NSMutableArray new];
    Class entityClass = objc_getClass("TFSTwitterEntityMedia");
    for (id item in media) {
        if (![item isKindOfClass:entityClass])
            continue;
        TFSTwitterEntityMedia* entity = item;
        if (entity.mediaType == 3 && entity.videoInfo.variants.count > 0)
            [result addObject:entity];
    }
    return [result copy];
}

static NSArray* NFBVideosFromModel(id model, NSUInteger depth) {
    if (!model || depth > 3)
        return nil;
    id entities = NFBObjectGetter(model, @"entities");
    NSArray* videos = NFBVideoMedia(NFBObjectGetter(entities, @"media"));
    if (videos)
        return videos;
    for (NSString* getter in @[@"status", @"representedStatus", @"statusViewModel", @"tweet"]) {
        id nested = NFBObjectGetter(model, getter);
        if (nested && nested != model) {
            videos = NFBVideosFromModel(nested, depth + 1);
            if (videos)
                return videos;
        }
    }
    return nil;
}

static NSArray* NFBInlineVideos(UIView* row) {
    NSArray* videos = NFBVideosFromModel(NFBObjectGetter(row, @"viewModel"), 0);
    if (videos)
        return videos;

    UIView* statusView = row.superview;
    while (statusView &&
           ![statusView isKindOfClass:objc_getClass("T1StandardStatusView")] &&
           ![statusView isKindOfClass:objc_getClass("T1TweetDetailsFocalStatusView")] &&
           ![statusView isKindOfClass:objc_getClass("T1ConversationFocalStatusView")]) {
        if ([statusView isKindOfClass:UITableViewCell.class] || [statusView isKindOfClass:UICollectionViewCell.class])
            return @[];
        statusView = statusView.superview;
    }
    if (!statusView)
        return @[];
    // Legacy models sometimes only expose inlineMediaInfos on the attachment.
    // Refuse ambiguous nested/quoted media instead of downloading the wrong post.
    __block NSArray* found = nil;
    __block NSUInteger mediaContainers = 0;
    EnumerateSubviewsRecursively(statusView, ^(UIView* view) {
        NSArray* infos = NFBObjectGetter(view, @"inlineMediaInfos");
        if (![infos isKindOfClass:NSArray.class] || !infos.count)
            return;
        mediaContainers++;
        NSMutableArray* entities = [NSMutableArray new];
        for (id info in infos) {
            id entity = NFBObjectGetter(info, @"mediaEntity");
            if (entity)
                [entities addObject:entity];
        }
        found = NFBVideoMedia(entities);
    });
    return mediaContainers == 1 ? (found ?: @[]) : @[];
}

static BOOL NFBIsNativeDownload(UIView* view) {
    NSString* name = NSStringFromClass(view.class).lowercaseString;
    // Only a host inline action class can qualify, not a generic button label.
    return [name containsString:@"inline"] && [name containsString:@"download"] &&
           [name containsString:@"button"];
}

static BOOL NFBIsHostAction(UIView* view) {
    NSString* name = NSStringFromClass(view.class).lowercaseString;
    return [name containsString:@"statusinline"] && [name containsString:@"button"];
}

static BOOL NFBIsNativeShare(UIView* view) {
    return NFBIsHostAction(view) && [NSStringFromClass(view.class).lowercaseString containsString:@"share"];
}

static BOOL NFBIsVisibleInRow(UIView* view, UIView* row) {
    if (!view || ![view isDescendantOfView:row])
        return NO;
    for (UIView* v = view; v && v != row; v = v.superview) {
        if (v.hidden || v.alpha <= 0.01)
            return NO;
    }
    CGRect frame = [view convertRect:view.bounds toView:row];
    return frame.size.width > 0 && frame.size.height > 0 && CGRectIntersectsRect(row.bounds, frame);
}

static BOOL NFBStartInlineDownload(UIView* row) {
    if (![BHTSettings boolForKey:@"download_videos"])
        return NO;
    NSArray* media = NFBInlineVideos(row);
    if (!media.count)
        return NO;
    DownloadInlineButton* handler = objc_getAssociatedObject(row, &NFBInlineDownloadHandlerKey);
    if (!handler) {
        handler = [DownloadInlineButton new];
        objc_setAssociatedObject(row, &NFBInlineDownloadHandlerKey, handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [handler presentDownloadOptionsForMediaEntities:media];
    return YES;
}

BOOL NFBHandleNativeInlineDownload(UIView* row, UIView* button) {
    if (!NFBIsNativeDownload(button) || !NFBIsVisibleInRow(button, row))
        return NO;
    return NFBStartInlineDownload(row);
}

void NFBUpdateInlineVideoDownload(UIView* row) {
    if (![NSThread isMainThread])
        return;
    UIButton* button = objc_getAssociatedObject(row, &NFBInlineDownloadButtonKey);
    if (![BHTSettings boolForKey:@"download_videos"] || !row.window || row.hidden ||
        CGRectIsEmpty(row.bounds) || !NFBInlineVideos(row).count) {
        button.hidden = YES;
        return;
    }

    __block UIView* share = nil;
    __block BOOL nativeDownload = NO;
    NSMutableArray<UIView*>* actions = [NSMutableArray new];
    EnumerateSubviewsRecursively(row, ^(UIView* view) {
        if (view == row || view == button || !NFBIsVisibleInRow(view, row))
            return;
        if (NFBIsNativeDownload(view))
            nativeDownload = YES;
        if (!NFBIsHostAction(view))
            return;
        // Avoid counting nested button internals as another independent slot.
        for (UIView* parent = view.superview; parent && parent != row; parent = parent.superview) {
            if (NFBIsHostAction(parent) || [parent isKindOfClass:objc_getClass("TTAStatusInlineActionsView")] ||
                [parent isKindOfClass:objc_getClass("T1StatusInlineActionsView")])
                return;
        }
        [actions addObject:view];
        if (NFBIsNativeShare(view))
            share = view;
    });
    if (nativeDownload || !share || actions.count < 2) {
        button.hidden = YES;
        return;
    }

    CGRect shareFrame = [share convertRect:share.bounds toView:row];
    BOOL shareOnRight = CGRectGetMidX(shareFrame) >= CGRectGetMidX(row.bounds);
    CGFloat edge = shareOnRight ? CGRectGetMinX(shareFrame) : CGRectGetMaxX(shareFrame);
    CGFloat neighbor = shareOnRight ? CGRectGetMinX(row.bounds) : CGRectGetMaxX(row.bounds);
    BOOL hasNeighbor = NO;
    for (UIView* action in actions) {
        if (action == share)
            continue;
        CGRect frame = [action convertRect:action.bounds toView:row];
        if (shareOnRight && CGRectGetMaxX(frame) <= edge + 0.5) {
            neighbor = MAX(neighbor, CGRectGetMaxX(frame));
            hasNeighbor = YES;
        } else if (!shareOnRight && CGRectGetMinX(frame) >= edge - 0.5) {
            neighbor = MIN(neighbor, CGRectGetMinX(frame));
            hasNeighbor = YES;
        }
    }
    const CGFloat minimumHitWidth = 32;
    CGFloat gap = fabs(edge - neighbor);
    CGFloat availableHeight = MIN(44, CGRectGetHeight(row.bounds));
    if (!hasNeighbor || gap < minimumHitWidth || availableHeight < 24) {
        // Never cover reply/like/bookmark/share or alter host constraints.
        button.hidden = YES;
        return;
    }
    CGFloat width = MIN(44, gap);
    CGFloat centerY = MIN(MAX(CGRectGetMidY(shareFrame), CGRectGetMinY(row.bounds) + availableHeight / 2),
                          CGRectGetMaxY(row.bounds) - availableHeight / 2);
    CGRect slot = CGRectMake((edge + neighbor) / 2 - width / 2, centerY - availableHeight / 2, width, availableHeight);
    for (UIView* action in actions) {
        if (CGRectIntersectsRect(CGRectInset(slot, 0.5, 0.5), [action convertRect:action.bounds toView:row])) {
            button.hidden = YES;
            return;
        }
    }
    if (!button) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold];
        [button setImage:[UIImage systemImageNamed:@"arrow.down" withConfiguration:config] forState:UIControlStateNormal];
        button.accessibilityIdentifier = @"XEnhance.InlineVideoDownload";
        button.accessibilityLabel = [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
        __weak UIView* weakRow = row;
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction* action) {
                    UIView* currentRow = weakRow;
                    if (currentRow && currentRow.window)
                        NFBStartInlineDownload(currentRow);
                }]
            forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(row, &NFBInlineDownloadButtonKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (button.superview != row)
        [row addSubview:button];
    button.frame = slot;
    button.tintColor = share.tintColor ?: UIColor.secondaryLabelColor;
    button.hidden = NO;
}

NSInteger NFBExistingDownloadItemIndex(NSArray* items) {
    // Match the host's actual localized action title when it is exposed.
    NSString* path = [NSBundle.mainBundle pathForResource:@"T1Strings_T1Strings" ofType:@"bundle"];
    NSBundle* hostStrings = path ? [NSBundle bundleWithPath:path] : nil;
    NSString* title = [hostStrings localizedStringForKey:@"DOWNLOAD_ACTIVITY_VIEW_LABEL" value:@"" table:nil];
    NSString* video = [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
    NSMutableSet* titles = [NSMutableSet setWithObjects:@"Download video", @"下载视频", @"下載影片", nil];
    if (title.length && ![title isEqualToString:@"DOWNLOAD_ACTIVITY_VIEW_LABEL"])
        [titles addObject:title];
    if (video.length)
        [titles addObject:video];
    for (NSUInteger index = 0; index < items.count; index++) {
        NSString* itemTitle = NFBObjectGetter(items[index], @"title");
        if ([itemTitle isKindOfClass:NSString.class] && [titles containsObject:itemTitle])
            return (NSInteger)index;
    }
    return NSNotFound;
}

NSString* NFBDownloadItemTitle(id item) {
    NSString* title = NFBObjectGetter(item, @"title");
    return [title isKindOfClass:NSString.class] && title.length ? title : [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
}
