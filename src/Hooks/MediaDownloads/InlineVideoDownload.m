#import "InlineVideoDownload.h"
#import "../HookHelpers.h"
#import "DownloadInlineButton.h"
#import "InlineDownloadLayout.h"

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
        if ((entity.mediaType == 2 || entity.mediaType == 3) && entity.videoInfo.variants.count > 0)
            [result addObject:entity];
    }
    return [result copy];
}

static NSArray* NFBVideosFromModel(id model, NSUInteger depth) {
    if (!model || depth > 3)
        return nil;
    id entities = NFBObjectGetter(model, @"entities");
    NSArray* videos = NFBVideoMedia(NFBObjectGetter(entities, @"media"));
    if (videos.count)
        return videos;
    for (NSString* getter in @[@"status", @"representedStatus", @"statusViewModel", @"tweet"]) {
        id nested = NFBObjectGetter(model, getter);
        if (nested && nested != model) {
            NSArray* candidate = NFBVideosFromModel(nested, depth + 1);
            if (candidate.count)
                return candidate;
            if (candidate)
                videos = candidate;
        }
    }
    return videos;
}

NSArray* NFBDownloadableMediaFromStatus(id status) {
    return NFBVideosFromModel(status, 0) ?: @[];
}

static BOOL NFBIsStatusView(UIView* view) {
    return [view isKindOfClass:objc_getClass("T1StandardStatusView")] ||
           [view isKindOfClass:objc_getClass("T1TweetDetailsFocalStatusView")] ||
           [view isKindOfClass:objc_getClass("T1ConversationFocalStatusView")];
}

static UIView* NFBContainingStatusView(UIView* view) {
    for (UIView* parent = view; parent; parent = parent.superview) {
        if (NFBIsStatusView(parent))
            return parent;
        if ([parent isKindOfClass:UITableViewCell.class] || [parent isKindOfClass:UICollectionViewCell.class])
            break;
    }
    return nil;
}

static BOOL NFBIsInlineActionsRow(UIView* view) {
    return [view isKindOfClass:objc_getClass("TTAStatusInlineActionsView")] ||
           [view isKindOfClass:objc_getClass("T1StatusInlineActionsView")];
}

static NSArray* NFBInlineVideos(UIView* row) {
    NSArray* videos = NFBVideosFromModel(NFBObjectGetter(row, @"viewModel"), 0);
    if (videos.count)
        return videos;

    UIView* statusView = NFBContainingStatusView(row.superview);
    if (!statusView)
        return @[];
    videos = NFBVideosFromModel(NFBObjectGetter(statusView, @"viewModel"), 0);
    if (videos.count)
        return videos;

    // The actual post attachment can supply the media model on legacy hosts.
    // Reject nested posts and multiple media containers (including quoted posts).
    __block NSArray* found = nil;
    __block NSUInteger mediaContainers = 0;
    EnumerateSubviewsRecursively(statusView, ^(UIView* view) {
        NSArray* infos = NFBObjectGetter(view, @"inlineMediaInfos");
        if (![infos isKindOfClass:NSArray.class] || !infos.count)
            return;
        mediaContainers++;
        if (NFBContainingStatusView(view) != statusView)
            return;
        // Unknown quoted/embedded view hierarchies are not reliable attachment
        // ownership evidence, even if the outer post has no other attachment.
        for (UIView* parent = view; parent && parent != statusView; parent = parent.superview) {
            NSString* name = NSStringFromClass(parent.class).lowercaseString;
            if ([name containsString:@"quote"] || [name containsString:@"embedded"])
                return;
        }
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

static BOOL NFBIsHostAction(UIView* view) {
    NSString* name = NSStringFromClass(view.class).lowercaseString;
    return ([name containsString:@"statusinline"] && [name containsString:@"button"]) ||
           [view isKindOfClass:UIControl.class] || [view isKindOfClass:UILabel.class] ||
           (view.isAccessibilityElement && (view.accessibilityTraits & UIAccessibilityTraitButton));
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

static NFBInlineRect NFBInlineRectFromCGRect(CGRect rect) {
    return (NFBInlineRect){rect.origin.x, rect.origin.y, rect.size.width, rect.size.height};
}

void NFBUpdateInlineVideoDownload(UIView* row) {
    if (![NSThread isMainThread])
        return;
    UIButton* button = objc_getAssociatedObject(row, &NFBInlineDownloadButtonKey);
    // Remove immediately when reused/detached. Tap always resolves the current
    // post again instead of capturing a preceding cell's model.
    if (![BHTSettings boolForKey:@"download_videos"] || !row.window || row.hidden ||
        CGRectIsEmpty(row.bounds) || !NFBInlineVideos(row).count) {
        [button removeFromSuperview];
        button.hidden = YES;
        return;
    }

    NSMutableArray<UIView*>* actions = [NSMutableArray new];
    EnumerateSubviewsRecursively(row, ^(UIView* view) {
        if (view == row || view == button || (button && [view isDescendantOfView:button]) ||
            !NFBIsVisibleInRow(view, row) || !NFBIsHostAction(view))
            return;
        for (UIView* parent = view.superview; parent && parent != row; parent = parent.superview) {
            if (NFBIsHostAction(parent) || NFBIsInlineActionsRow(parent))
                return;
        }
        [actions addObject:view];
    });
    if (!actions.count || actions.count > 64) {
        button.hidden = YES;
        return;
    }
    NFBInlineRect occupied[64];
    for (NSUInteger i = 0; i < actions.count; i++) {
        CGRect frame = [actions[i] convertRect:actions[i].bounds toView:row];
        occupied[i] = NFBInlineRectFromCGRect(CGRectInset(frame, -1, -1));
    }
    NFBInlineRect placement;
    BOOL rtl = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat centerY = CGRectGetMidY([actions.firstObject convertRect:actions.firstObject.bounds toView:row]);
    if (!NFBFindInlineDownloadSlot(NFBInlineRectFromCGRect(row.bounds), occupied,
                                   actions.count, centerY, rtl, &placement)) {
        // The separately labeled share-menu entry remains available when
        // there is no safe inline position; don't cover a host control.
        button.hidden = YES;
        return;
    }
    CGRect slot = CGRectMake(placement.x, placement.y, placement.width, placement.height);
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
    button.tintColor = actions.lastObject.tintColor ?: UIColor.secondaryLabelColor;
    [row bringSubviewToFront:button];
    button.hidden = NO;
}

void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView) {
    UIView* row = NFBObjectGetter(statusView, @"visibleInlineActionsView");
    if ([row isKindOfClass:UIView.class] && NFBIsInlineActionsRow(row) &&
        NFBContainingStatusView(row.superview) == statusView)
        NFBUpdateInlineVideoDownload(row);
}

NSString* NFBPluginDownloadItemTitle(void) {
    return [@"XEnhance · " stringByAppendingString:[[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"]];
}

BOOL NFBContainsPluginDownloadItem(NSArray* items) {
    NSString* title = NFBPluginDownloadItemTitle();
    for (id item in items) {
        if ([NFBObjectGetter(item, @"title") isEqual:title])
            return YES;
    }
    return NO;
}
