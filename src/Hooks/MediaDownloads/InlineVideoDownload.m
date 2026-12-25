#import "InlineVideoDownload.h"
#import "../HookHelpers.h"
#import "DownloadInlineButton.h"
#import "InlineDownloadLayout.h"

static char NFBInlineDownloadButtonKey;
static char NFBInlineDownloadHandlerKey;
static char NFBInlineLayoutKey;
static char NFBInlineUpdatingKey;
static char NFBMenuOwnerKey;
static char NFBMenuMediaKey;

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

// Swift views may expose an Objective-C object ivar rather than a getter.
// Only read object-encoded fields; never interpret Swift struct storage.
static id NFBModelField(id object, NSString* name) {
    id value = NFBObjectGetter(object, name);
    if (value)
        return value;
    Ivar ivar = object ? class_getInstanceVariable([object class], name.UTF8String) : NULL;
    const char* type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    return type && type[0] == '@' ? object_getIvar(object, ivar) : nil;
}

static NSArray* NFBVideosFromModel(id model, NSUInteger depth) {
    if (!model || depth > 3)
        return nil;
    NSArray* single = NFBVideoMedia(@[model]);
    if (single.count)
        return single;
    id entities = NFBObjectGetter(model, @"entities");
    NSArray* videos = NFBVideoMedia(NFBObjectGetter(entities, @"media"));
    if (videos.count)
        return videos;
    for (NSString* getter in @[@"status", @"representedStatus", @"statusViewModel", @"tweet",
                               @"viewModel", @"mediaEntity", @"mediaInfo", @"inlineMediaInfo",
                               @"sourceStatus", @"tweetViewModel"]) {
        id nested = NFBModelField(model, getter);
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
    NSArray* videos = NFBVideosFromModel(row, 0);
    if (videos.count)
        return videos;

    UIView* statusView = NFBContainingStatusView(row.superview);
    if (!statusView)
        return @[];
    videos = NFBVideosFromModel(statusView, 0);
    if (!videos.count)
        videos = NFBVideosFromModel(NFBObjectGetter(statusView, @"eventHandler"), 0);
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
        NSArray* candidate = NFBVideoMedia(entities);
        if (candidate.count && ![candidate isEqualToArray:found]) {
            mediaContainers++;
            found = candidate;
        }
    });
    return mediaContainers == 1 ? (found ?: @[]) : @[];
}

static BOOL NFBIsHostAction(UIView* view) {
    NSString* name = NSStringFromClass(view.class).lowercaseString;
    return ([name containsString:@"statusinline"] && [name containsString:@"button"]) ||
           [view isKindOfClass:UIControl.class] ||
           (view.isAccessibilityElement && (view.accessibilityTraits & UIAccessibilityTraitButton));
}

static NSString* NFBControlIdentity(UIView* view) {
    return [NSString stringWithFormat:@"%@ %@ %@", NSStringFromClass(view.class),
                                      view.accessibilityIdentifier ?: @"", view.accessibilityLabel ?: @""]
        .lowercaseString;
}

static BOOL NFBIsShare(UIView* view) {
    NSString* identity = NFBControlIdentity(view);
    return [identity containsString:@"share"] || [identity containsString:@"分享"];
}

static BOOL NFBIsMore(UIView* view) {
    NSString* identity = NFBControlIdentity(view);
    return [identity containsString:@"overflow"] || [identity containsString:@"more"] ||
           [identity containsString:@"ellipsis"] || [identity containsString:@"options"] ||
           [identity containsString:@"更多"] || [identity containsString:@"选项"];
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

static NSArray* NFBFullscreenVideos(UIView* owner) {
    // Resolve only the active player/card ancestry, never a neighbouring page,
    // a global last-played URL, or a previous card's captured model.
    for (UIView* view = owner; view; view = view.superview) {
        NSString* name = NSStringFromClass(view.class);
        if ([name containsString:@"VideoControlsView"] || [name containsString:@"BottomBarControls"] ||
            [name containsString:@"ImmersiveVideoPageView"] ||
            [name containsString:@"ImmersiveCardView"]) {
            NSArray* media = NFBVideosFromModel(view, 0);
            if (media.count)
                return media;
            if ([name containsString:@"ImmersiveCardView"]) {
                // Some hosts keep controls beside the page instead of inside it.
                // Accept exactly one visible page in this card, not a feed-wide scan.
                __block UIView* page = nil;
                __block NSUInteger visiblePages = 0;
                EnumerateSubviewsRecursively(view, ^(UIView* child) {
                    if (![NSStringFromClass(child.class) containsString:@"ImmersiveVideoPageView"] ||
                        child.hidden || child.alpha <= 0.01 || !child.window)
                        return;
                    CGRect rect = [child convertRect:child.bounds toView:view];
                    if (CGRectIsEmpty(rect) || !CGRectIntersectsRect(rect, view.bounds))
                        return;
                    page = child;
                    visiblePages++;
                });
                if (visiblePages == 1)
                    return NFBVideosFromModel(page, 0) ?: @[];
                break;
            }
        }
    }
    return @[];
}

static NSArray* NFBMediaForOwner(UIView* owner, BOOL fullscreen) {
    if (fullscreen)
        return NFBFullscreenVideos(owner);
    if (NFBIsInlineActionsRow(owner))
        return NFBInlineVideos(owner);
    NSArray* media = NFBVideosFromModel(owner, 0);
    if (!media.count)
        media = NFBVideosFromModel(NFBObjectGetter(owner, @"eventHandler"), 0);
    if (media.count)
        return media;
    UIView* row = NFBObjectGetter(owner, @"visibleInlineActionsView");
    if (NFBIsInlineActionsRow(row))
        return NFBInlineVideos(row);
    __block NSArray* found = nil;
    EnumerateSubviewsRecursively(owner, ^(UIView* view) {
        if (!found.count && NFBIsInlineActionsRow(view) &&
            NFBContainingStatusView(view.superview) == owner)
            found = NFBInlineVideos(view);
    });
    return found ?: @[];
}

static BOOL NFBStartDownload(UIView* owner, BOOL fullscreen) {
    if (![BHTSettings boolForKey:@"download_videos"] || !owner.window)
        return NO;
    NSArray* media = NFBMediaForOwner(owner, fullscreen);
    if (!media.count)
        return NO;
    DownloadInlineButton* handler = objc_getAssociatedObject(owner, &NFBInlineDownloadHandlerKey);
    if (!handler) {
        handler = [DownloadInlineButton new];
        objc_setAssociatedObject(owner, &NFBInlineDownloadHandlerKey, handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [handler presentDownloadOptionsForMediaEntities:media];
    return YES;
}

static NFBInlineRect NFBInlineRectFromCGRect(CGRect rect) {
    return (NFBInlineRect){rect.origin.x, rect.origin.y, rect.size.width, rect.size.height};
}

@interface NFBActionPlacement : NSObject
@property (nonatomic, weak) UIView* view;
@property (nonatomic, assign) CGPoint originalCenter;
@property (nonatomic, assign) CGPoint appliedCenter;
@property (nonatomic, assign) CGAffineTransform originalTransform;
@property (nonatomic, assign) CGAffineTransform appliedTransform;
@end
@implementation NFBActionPlacement
@end

void NFBRestoreInlineVideoDownload(UIView* row) {
    NSArray<NFBActionPlacement*>* placements = objc_getAssociatedObject(row, &NFBInlineLayoutKey);
    for (NFBActionPlacement* placement in placements) {
        UIView* view = placement.view;
        if (!view)
            continue;
        // A host relayout/reuse may already have overwritten our geometry.
        if (CGPointEqualToPoint(view.center, placement.appliedCenter))
            view.center = placement.originalCenter;
        if (CGAffineTransformEqualToTransform(view.transform, placement.appliedTransform))
            view.transform = placement.originalTransform;
    }
    objc_setAssociatedObject(row, &NFBInlineLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static UIButton* NFBDownloadButton(UIView* owner, BOOL fullscreen) {
    UIButton* button = objc_getAssociatedObject(owner, &NFBInlineDownloadButtonKey);
    if (!button) {
        button = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightSemibold];
        [button setImage:[UIImage systemImageNamed:@"arrow.down" withConfiguration:config] forState:UIControlStateNormal];
        button.accessibilityIdentifier = fullscreen ? @"XEnhance.FullscreenVideoDownload" : @"XEnhance.InlineVideoDownload";
        button.accessibilityLabel = [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
        __weak UIView* weakOwner = owner;
        [button addAction:[UIAction actionWithHandler:^(__unused UIAction* action) {
                    UIView* current = weakOwner;
                    if (current)
                        NFBStartDownload(current, fullscreen);
                }]
            forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(owner, &NFBInlineDownloadButtonKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return button;
}

static NSArray<UIView*>* NFBRowActions(UIView* row, UIButton* plugin) {
    NSMutableArray<UIView*>* actions = [NSMutableArray new];
    EnumerateSubviewsRecursively(row, ^(UIView* view) {
        if (view == row || view == plugin || (plugin && [view isDescendantOfView:plugin]) ||
            !NFBIsVisibleInRow(view, row) || !NFBIsHostAction(view))
            return;
        for (UIView* parent = view.superview; parent && parent != row; parent = parent.superview) {
            if (NFBIsHostAction(parent) || NFBIsInlineActionsRow(parent))
                return;
        }
        [actions addObject:view];
    });
    return [actions sortedArrayUsingComparator:^NSComparisonResult(UIView* first, UIView* second) {
        CGFloat a = CGRectGetMidX([first convertRect:first.bounds toView:row]);
        CGFloat b = CGRectGetMidX([second convertRect:second.bounds toView:row]);
        return a < b ? NSOrderedAscending : a > b ? NSOrderedDescending
                                                  : NSOrderedSame;
    }];
}

static BOOL NFBInstallInEqualStack(UIView* row, NSArray<UIView*>* actions, UIView* share,
                                   UIButton* button) {
    UIStackView* stack = nil;
    for (UIView* parent = share.superview; parent; parent = parent.superview) {
        if ([parent isKindOfClass:UIStackView.class]) {
            stack = (UIStackView*)parent;
            break;
        }
        if (parent == row)
            break;
    }
    if (!stack || stack.axis != UILayoutConstraintAxisHorizontal ||
        stack.distribution != UIStackViewDistributionFillEqually ||
        stack.bounds.size.width < 32 * (actions.count + 1) + stack.spacing * actions.count)
        return NO;
    NSMutableSet* units = [NSMutableSet new];
    UIView* shareUnit = nil;
    for (UIView* action in actions) {
        UIView* unit = action;
        while (unit.superview && unit.superview != stack)
            unit = unit.superview;
        if (unit.superview != stack || ![stack.arrangedSubviews containsObject:unit] ||
            [units containsObject:unit])
            return NO;
        [units addObject:unit];
        if (action == share)
            shareUnit = unit;
    }
    for (UIView* arranged in stack.arrangedSubviews) {
        if (arranged != button && !arranged.hidden && ![units containsObject:arranged])
            return NO;
    }
    if (!shareUnit)
        return NO;
    // UIStackView's arranged order is semantic: insert before share in both
    // directions. Only use fillEqually, where the host can resize all actions.
    NSUInteger shareIndex = [stack.arrangedSubviews indexOfObject:shareUnit];
    NSUInteger currentIndex = [stack.arrangedSubviews indexOfObject:button];
    if (currentIndex != NSNotFound && currentIndex + 1 == shareIndex)
        return YES;
    if (currentIndex != NSNotFound) {
        [stack removeArrangedSubview:button];
        [button removeFromSuperview];
    }
    shareIndex = [stack.arrangedSubviews indexOfObject:shareUnit];
    [stack insertArrangedSubview:button atIndex:shareIndex];
    button.hidden = NO;
    return YES;
}

static BOOL NFBExpandRow(UIView* row, NSArray<UIView*>* actions, NSUInteger insertion,
                         CGRect* slot) {
    if (actions.count < 3 || actions.count > 12)
        return NO;
    // Only adjust siblings in the actual action container. Other layouts can
    // still use the menu fallback; do not rearrange unrelated host views.
    UIView* container = actions.firstObject.superview;
    while (container && container != row) {
        BOOL containsAll = YES;
        for (UIView* action in actions)
            containsAll &= [action isDescendantOfView:container];
        if (containsAll)
            break;
        container = container.superview;
    }
    if (!container || [container isKindOfClass:UIStackView.class])
        return NO;
    NSMutableArray<UIView*>* units = [NSMutableArray new];
    NFBInlineRect native[12], planned[13];
    for (NSUInteger i = 0; i < actions.count; ++i) {
        UIView* unit = actions[i];
        while (unit.superview && unit.superview != container)
            unit = unit.superview;
        if (unit.superview != container || [units containsObject:unit])
            return NO;
        [units addObject:unit];
        native[i] = NFBInlineRectFromCGRect([unit convertRect:unit.bounds toView:container]);
    }
    // Don't move a container with an independent visible sibling such as a
    // slider or a separate label; the menu path remains available.
    for (UIView* sibling in container.subviews) {
        if ([units containsObject:sibling] || sibling.hidden || sibling.alpha <= 0.01 ||
            [sibling.accessibilityIdentifier hasPrefix:@"XEnhance."])
            continue;
        if (NFBIsHostAction(sibling) || [sibling isKindOfClass:UILabel.class])
            return NO;
    }
    if (!NFBPlanExpandedActions(NFBInlineRectFromCGRect(container.bounds), native,
                                actions.count, insertion, planned))
        return NO;
    NSMutableArray* placements = [NSMutableArray new];
    for (NSUInteger i = 0; i < actions.count; ++i) {
        UIView* view = units[i];
        NFBInlineRect target = planned[i < insertion ? i : i + 1];
        NFBActionPlacement* placement = [NFBActionPlacement new];
        placement.view = view;
        placement.originalCenter = view.center;
        placement.originalTransform = view.transform;
        CGFloat scale = fmin(1, target.width / native[i].width);
        view.transform = CGAffineTransformScale(view.transform, scale, scale);
        view.center = CGPointMake(target.x + target.width / 2, view.center.y);
        placement.appliedCenter = view.center;
        placement.appliedTransform = view.transform;
        [placements addObject:placement];
    }
    objc_setAssociatedObject(row, &NFBInlineLayoutKey, placements, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NFBInlineRect rect = planned[insertion];
    *slot = [container convertRect:CGRectMake(rect.x, rect.y, rect.width, rect.height) toView:row];
    return YES;
}

void NFBUpdateInlineVideoDownload(UIView* row) {
    if (![NSThread isMainThread] || objc_getAssociatedObject(row, &NFBInlineUpdatingKey))
        return;
    objc_setAssociatedObject(row, &NFBInlineUpdatingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NFBRestoreInlineVideoDownload(row);
        UIButton* button = objc_getAssociatedObject(row, &NFBInlineDownloadButtonKey);
        if (![BHTSettings boolForKey:@"download_videos"] || !row.window || row.hidden ||
            CGRectIsEmpty(row.bounds) || !NFBInlineVideos(row).count) {
            [button removeFromSuperview];
            return;
        }
        NSArray<UIView*>* actions = NFBRowActions(row, button);
        if (actions.count < 2 || actions.count > 12) {
            [button removeFromSuperview];
            return;
        }
        BOOL rtl = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        NSUInteger share = [actions indexOfObjectPassingTest:^BOOL(UIView* view, NSUInteger idx, BOOL* stop) {
            return NFBIsShare(view);
        }];
        if (share == NSNotFound) {
            [button removeFromSuperview];
            return;
        }
        NSUInteger insertion = rtl ? share + 1 : share;
        button = NFBDownloadButton(row, NO);
        button.tintColor = actions[share].tintColor ?: UIColor.secondaryLabelColor;
        if (NFBInstallInEqualStack(row, actions, actions[share], button))
            return;
        if ([button.superview isKindOfClass:UIStackView.class])
            [button removeFromSuperview];
        CGRect slot = CGRectZero;
        if (!NFBExpandRow(row, actions, insertion, &slot)) {
            // A free slot is acceptable only immediately next to share.
            CGRect shareRect = [actions[share] convertRect:actions[share].bounds toView:row];
            CGFloat edge = rtl ? CGRectGetMaxX(shareRect) : CGRectGetMinX(shareRect);
            CGFloat other = rtl ? CGRectGetMaxX(row.bounds) : CGRectGetMinX(row.bounds);
            if ((!rtl && share > 0) || (rtl && share + 1 < actions.count)) {
                UIView* neighbor = actions[rtl ? share + 1 : share - 1];
                CGRect r = [neighbor convertRect:neighbor.bounds toView:row];
                other = rtl ? CGRectGetMinX(r) : CGRectGetMaxX(r);
            }
            CGFloat gap = rtl ? other - edge : edge - other;
            if (gap < 32) {
                [button removeFromSuperview];
                return;
            }
            CGFloat width = fmin(44, gap);
            slot = CGRectMake(rtl ? edge : edge - width, CGRectGetMinY(row.bounds),
                              width, fmin(44, CGRectGetHeight(row.bounds)));
        }
        button = NFBDownloadButton(row, NO);
        if (button.superview != row)
            [row addSubview:button];
        button.frame = slot;
        button.tintColor = actions[share].tintColor ?: UIColor.secondaryLabelColor;
        button.hidden = NO;
        [row bringSubviewToFront:button];
    } @finally {
        objc_setAssociatedObject(row, &NFBInlineUpdatingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL NFBIsDownloadAction(UIMenuElement* item) {
    return [item isKindOfClass:UIAction.class] &&
           [((UIAction*)item).identifier isEqualToString:@"XEnhance.DownloadVideo"];
}

static UIMenu* NFBMenuWithoutDownload(UIMenu* menu) {
    NSMutableArray* children = [NSMutableArray new];
    BOOL changed = NO;
    for (UIMenuElement* item in menu.children) {
        if (NFBIsDownloadAction(item)) {
            changed = YES;
            continue;
        }
        if ([item isKindOfClass:UIMenu.class]) {
            UIMenu* cleaned = NFBMenuWithoutDownload((UIMenu*)item);
            changed |= cleaned != item;
            [children addObject:cleaned];
        } else {
            [children addObject:item];
        }
    }
    return changed ? [menu menuByReplacingChildren:children] : menu;
}

// Insert only into an existing UIKit primary menu belonging to this post or
// player. Native elements (including native download) are never filtered.
static void NFBUpdatePrimaryMenus(UIView* owner, BOOL fullscreen) {
    NSArray* media = owner.window && [BHTSettings boolForKey:@"download_videos"]
                         ? NFBMediaForOwner(owner, fullscreen)
                         : @[];
    BOOL enabled = media.count > 0;
    NSMutableArray<UIButton*>* candidates = [NSMutableArray new];
    EnumerateSubviewsRecursively(owner, ^(UIView* view) {
        if (![view isKindOfClass:UIButton.class])
            return;
        UIButton* button = (UIButton*)view;
        if (!button.menu || NFBIsShare(button))
            return;
        if (!fullscreen && NFBContainingStatusView(button) != owner)
            return;
        for (UIView* parent = button.superview; parent && parent != owner; parent = parent.superview) {
            NSString* name = NSStringFromClass(parent.class).lowercaseString;
            if ([name containsString:@"quote"] || [name containsString:@"embedded"])
                return;
        }
        [candidates addObject:button];
    });
    UIButton* selected = nil;
    for (UIButton* button in candidates) {
        if (NFBIsMore(button) && NFBIsVisibleInRow(button, owner)) {
            selected = button;
            break;
        }
    }
    if (!selected && fullscreen && candidates.count == 1)
        selected = candidates.firstObject;
    for (UIButton* button in candidates) {
        UIMenu* menu = button.menu;
        BOOL hasTopAction = NFBIsDownloadAction(menu.children.firstObject);
        if (enabled && button == selected && hasTopAction &&
            [objc_getAssociatedObject(button, &NFBMenuOwnerKey) nonretainedObjectValue] == owner &&
            [objc_getAssociatedObject(button, &NFBMenuMediaKey) isEqual:media])
            continue;
        UIMenu* cleaned = NFBMenuWithoutDownload(menu);
        if (enabled && button == selected) {
            __weak UIView* weakOwner = owner;
            UIAction* action = [UIAction actionWithTitle:NFBPluginDownloadItemTitle()
                                                   image:[UIImage systemImageNamed:@"arrow.down"]
                                              identifier:@"XEnhance.DownloadVideo"
                                                 handler:^(__unused UIAction* sender) {
                                                     UIView* current = weakOwner;
                                                     if (current && [NFBMediaForOwner(current, fullscreen) isEqual:media])
                                                         NFBStartDownload(current, fullscreen);
                                                 }];
            cleaned = [cleaned menuByReplacingChildren:[@[action] arrayByAddingObjectsFromArray:cleaned.children]];
            objc_setAssociatedObject(button, &NFBMenuOwnerKey, [NSValue valueWithNonretainedObject:owner], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(button, &NFBMenuMediaKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            objc_setAssociatedObject(button, &NFBMenuOwnerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(button, &NFBMenuMediaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (cleaned != menu)
            button.menu = cleaned;
    }
}

void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView) {
    UIView* row = NFBObjectGetter(statusView, @"visibleInlineActionsView");
    if ([row isKindOfClass:UIView.class] && NFBIsInlineActionsRow(row) &&
        NFBContainingStatusView(row.superview) == statusView) {
        NFBUpdateInlineVideoDownload(row);
    } else {
        EnumerateSubviewsRecursively(statusView, ^(UIView* view) {
            if (NFBIsInlineActionsRow(view) && NFBContainingStatusView(view.superview) == statusView)
                NFBUpdateInlineVideoDownload(view);
        });
    }
    NFBUpdatePrimaryMenus(statusView, NO);
}

void NFBUpdateFullscreenVideoDownload(UIView* controls) {
    if (![NSThread isMainThread] || objc_getAssociatedObject(controls, &NFBInlineUpdatingKey))
        return;
    objc_setAssociatedObject(controls, &NFBInlineUpdatingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NFBRestoreInlineVideoDownload(controls);
        BOOL insideBottomBar = NO;
        for (UIView* parent = controls.superview; parent; parent = parent.superview) {
            if ([NSStringFromClass(parent.class) containsString:@"BottomBarControls"]) {
                insideBottomBar = YES;
                break;
            }
        }
        if (!insideBottomBar)
            NFBUpdatePrimaryMenus(controls, YES);
        UIButton* button = objc_getAssociatedObject(controls, &NFBInlineDownloadButtonKey);
        if (!controls.window || ![BHTSettings boolForKey:@"download_videos"] ||
            !NFBFullscreenVideos(controls).count || controls.hidden || controls.alpha <= 0.01) {
            [button removeFromSuperview];
            return;
        }
        // Prefer a separate control inside the player's actual toolbar, without
        // overlaying a scrubber or replacing an existing native download action.
        NSArray<UIView*>* actions = NFBRowActions(controls, button);
        if (actions.count < 2 || actions.count > 64 || controls.bounds.size.height > 90) {
            [button removeFromSuperview];
            return;
        }
        NFBInlineRect occupied[64], placement;
        for (NSUInteger i = 0; i < actions.count; ++i)
            occupied[i] = NFBInlineRectFromCGRect(CGRectInset([actions[i] convertRect:actions[i].bounds toView:controls], -2, -2));
        CGFloat center = CGRectGetMidY([actions.lastObject convertRect:actions.lastObject.bounds toView:controls]);
        BOOL rtl = controls.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        CGRect slot = CGRectZero;
        if (NFBFindInlineDownloadSlot(NFBInlineRectFromCGRect(controls.bounds), occupied, actions.count,
                                      center, rtl, &placement)) {
            slot = CGRectMake(placement.x, placement.y, placement.width, placement.height);
        } else {
            // Only reflow a small toolbar when its More button is identified; a
            // scrubber or vertically arranged controls must never be compressed.
            NSUInteger more = [actions indexOfObjectPassingTest:^BOOL(UIView* view, NSUInteger idx, BOOL* stop) {
                return NFBIsMore(view);
            }];
            if (more == NSNotFound || !NFBExpandRow(controls, actions, rtl ? more + 1 : more, &slot)) {
                [button removeFromSuperview];
                return;
            }
        }
        button = NFBDownloadButton(controls, YES);
        if (button.superview != controls)
            [controls addSubview:button];
        button.frame = slot;
        button.tintColor = actions.lastObject.tintColor;
        button.hidden = NO;
        [controls bringSubviewToFront:button];
    } @finally {
        objc_setAssociatedObject(controls, &NFBInlineUpdatingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

void NFBUpdateFullscreenPrimaryMenu(UIView* bottomBar) {
    if ([NSThread isMainThread])
        NFBUpdatePrimaryMenus(bottomBar, YES);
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
