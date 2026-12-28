#import "InlineVideoDownload.h"
#import <stdlib.h>
#import <string.h>
#import <substrate.h>
#import "../HookHelpers.h"
#import "DownloadInlineButton.h"
#import "InlineDownloadLayout.h"

static char NFBInlineDownloadButtonKey;
static char NFBInlineDownloadHandlerKey;
static char NFBInlineLayoutKey;
static char NFBInlineRowMediaKey;
static char NFBInlineUpdatingKey;
static char NFBVisualPreviewKey;
static char NFBVisualMenuPreviewKey;
static char NFBMenuOwnerKey;
static char NFBMenuMediaKey;
static char NFBCardUpdateKey;
static char NFBCardUpdateTimeKey;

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
    NSArray* represented = NFBVideoMedia(NFBObjectGetter(model, @"representedMediaEntities"));
    if (represented.count)
        return represented;
    id entities = NFBObjectGetter(model, @"entities");
    NSArray* videos = NFBVideoMedia(NFBObjectGetter(entities, @"media"));
    if (videos.count)
        return videos;
    for (NSString* getter in @[@"status", @"representedStatus", @"statusViewModel", @"tweet",
                               @"viewModel", @"mediaEntity", @"mediaInfo", @"inlineMediaInfo",
                               @"sourceStatus", @"tweetViewModel", @"retweetedStatus", @"retweetedTweet",
                               @"originalStatus", @"originalTweet", @"quotedStatus", @"quotedTweet"]) {
        id nested = NFBModelField(model, getter);
        if (nested && nested != model) {
            NSArray* candidate = NFBVideosFromModel(nested, depth + 1);
            if (candidate.count)
                return candidate;
            if (candidate)
                videos = candidate;
        }
    }
    return videos ?: represented;
}

NSArray* NFBDownloadableMediaFromStatus(id status) {
    return NFBVideosFromModel(status, 0) ?: @[];
}

static NSArray* NFBInlineVideos(UIView* row);

@interface XEnhanceVideoRowAction : UIButton
@property (nonatomic, weak) UIView* actionRow;
@property (nonatomic, weak) id delegate;
@property (nonatomic, strong) id viewModel;
@property (nonatomic, strong) id buttonAnimator;
@property (nonatomic) NSUInteger inlineActionType;
@property (nonatomic) NSUInteger displayType;
@property (nonatomic) UIEdgeInsets hitTestEdgeInsets;
@property (nonatomic) CGFloat symbolSide;
@property (nonatomic, strong) DownloadInlineButton* downloadHandler;
- (void)xenhanceUpdateEnabled;
@end

@implementation XEnhanceVideoRowAction
+ (CGSize)buttonImageSizeUsingViewModel:(id)model options:(NSUInteger)options
                     overrideButtonSize:(CGSize)overrideSize
                                account:(id)account {
    if (NFBInlineSymbolSizeFits(overrideSize.width, overrideSize.height))
        return overrideSize;
    return CGSizeMake(19, 19);
}
- (CGSize)buttonImageSizeUsingViewModel:(id)model options:(NSUInteger)options
                     overrideButtonSize:(CGSize)overrideSize
                                account:(id)account {
    return [self.class buttonImageSizeUsingViewModel:model
                                             options:options
                                  overrideButtonSize:overrideSize
                                             account:account];
}
+ (UIImage*)_t1_imageNamed:(NSString*)name fitSize:(CGSize)size fillColor:(UIColor*)color {
    CGFloat side = MAX(8, MIN(40, MIN(size.width, size.height)));
    UIImage* image = [UIImage systemImageNamed:@"arrow.down"
                             withConfiguration:
                                 [UIImageSymbolConfiguration configurationWithPointSize:side
                                                                                 weight:UIImageSymbolWeightMedium]];
    return color ? [image imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal] : image;
}
- (UIImage*)_t1_imageNamed:(NSString*)name fitSize:(CGSize)size fillColor:(UIColor*)color {
    return [self.class _t1_imageNamed:name fitSize:size fillColor:color];
}
+ (CGFloat)extraWidth {
    return 0;
}
- (CGFloat)extraWidth {
    return 0;
}
+ (BOOL)shouldShowCount {
    return NO;
}
- (BOOL)shouldShowCount {
    return NO;
}
+ (NSUInteger)visibility {
    return 1;
}
- (NSUInteger)visibility {
    return 1;
}
- (void)xenhanceRefreshImage {
    UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:self.symbolSide
                                                                                         weight:UIImageSymbolWeightMedium];
    [self setImage:[UIImage systemImageNamed:@"arrow.down" withConfiguration:config] forState:UIControlStateNormal];
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.symbolSide = 19;
        self.accessibilityIdentifier = @"XEnhance.FactoryVideoDownload";
        self.accessibilityLabel = [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        [self addTarget:self action:@selector(xenhanceTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self xenhanceRefreshImage];
    }
    return self;
}
- (instancetype)initWithOptions:(NSUInteger)options overrideSize:(id)size account:(id)account {
    return [self initWithInlineActionType:0 options:options overrideSize:size account:account];
}
- (instancetype)initWithInlineActionType:(NSUInteger)type options:(NSUInteger)options
                            overrideSize:(id)size
                                 account:(id)account {
    if ((self = [self initWithFrame:CGRectZero])) {
        self.inlineActionType = type;
        CGSize requestedSize = CGSizeZero;
        if ([size isKindOfClass:NSValue.class] &&
            strcmp([(NSValue*)size objCType], @encode(CGSize)) == 0)
            requestedSize = [(NSValue*)size CGSizeValue];
        CGSize symbol = [self.class buttonImageSizeUsingViewModel:nil
                                                          options:options
                                               overrideButtonSize:requestedSize
                                                          account:account];
        self.symbolSide = MIN(symbol.width, symbol.height);
        [self xenhanceRefreshImage];
    }
    return self;
}
- (void)setViewModel:(id)viewModel {
    _viewModel = viewModel;
    [self xenhanceUpdateEnabled];
}
- (void)statusDidUpdate:(id)status options:(NSUInteger)options
     displayTextOptions:(NSUInteger)displayOptions
               animated:(BOOL)animated {
    self.viewModel = status;
}
- (void)statusDidUpdate:(id)status options:(NSUInteger)options
     displayTextOptions:(NSUInteger)displayOptions
               animated:(BOOL)animated
        featureSwitches:(id)switches {
    [self statusDidUpdate:status options:options displayTextOptions:displayOptions animated:animated];
}
- (void)setTouchInsets:(UIEdgeInsets)insets {
    self.hitTestEdgeInsets = insets;
}
- (CGSize)intrinsicContentSize {
    return CGSizeMake(MAX(28, self.symbolSide + 8), MAX(28, self.symbolSide + 8));
}
- (CGSize)sizeThatFits:(CGSize)size {
    CGSize preferred = self.intrinsicContentSize;
    return CGSizeMake(size.width > 0 ? MIN(size.width, preferred.width) : preferred.width,
                      size.height > 0 ? MIN(size.height, preferred.height) : preferred.height);
}
- (CGRect)imageRectForContentRect:(CGRect)rect {
    CGFloat side = MAX(0, MIN(self.symbolSide, MIN(rect.size.width, rect.size.height)));
    return CGRectMake(CGRectGetMidX(rect) - side / 2, CGRectGetMidY(rect) - side / 2, side, side);
}
- (NSArray*)xenhanceCurrentMedia {
    UIView* row = self.actionRow;
    if (row) {
        if (!row.window || ![self isDescendantOfView:row])
            return @[];
        return NFBInlineVideos(row);
    }
    id current = NFBObjectGetter(self.delegate, @"viewModel");
    NSArray* bound = NFBDownloadableMediaFromStatus(self.viewModel);
    if (!current)
        return bound;
    NSArray* live = NFBDownloadableMediaFromStatus(current);
    // If both bindings exist but disagree, wait for the next host update rather
    // than downloading a previous cell's video during reuse.
    if (self.viewModel && ![live isEqualToArray:bound])
        return @[];
    return live;
}
- (void)xenhanceUpdateEnabled {
    BOOL enabled = [BHTSettings boolForKey:@"download_videos"] && [self xenhanceCurrentMedia].count > 0;
    if (self.actionRow && self.hidden == enabled)
        self.hidden = !enabled;
    if (self.enabled != enabled)
        self.enabled = enabled;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self xenhanceUpdateEnabled];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [self xenhanceUpdateEnabled];
}
- (void)xenhanceTapped:(id)sender {
    if (!self.window || !self.enabled || ![BHTSettings boolForKey:@"download_videos"])
        return;
    NSArray* media = [self xenhanceCurrentMedia];
    if (!media.count)
        return;
    if (!self.downloadHandler)
        self.downloadHandler = [DownloadInlineButton new];
    [self.downloadHandler presentDownloadOptionsForMediaEntities:media];
}
@end

void NFBInsertVideoRowAction(NSMutableArray* classes, id model) {
    if (!classes.count || !model || ![BHTSettings boolForKey:@"download_videos"] ||
        [classes containsObject:XEnhanceVideoRowAction.class])
        return;

    Class share = objc_getClass("TTAStatusInlineShareButton");
    Class bookmark = objc_getClass("TTAStatusInlineBookmarkButton");
    NSUInteger shared = share ? [classes indexOfObject:share] : NSNotFound;
    NSUInteger saved = bookmark ? [classes indexOfObject:bookmark] : NSNotFound;
    size_t index = 0;
    if (NFBInlineInsertionIndex(classes.count, saved, shared, &index) &&
        NFBDownloadableMediaFromStatus(model).count)
        [classes insertObject:XEnhanceVideoRowAction.class atIndex:index];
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

static BOOL NFBIsNativeDownload(UIView* view) {
    if (![view isKindOfClass:UIControl.class] && !(view.accessibilityTraits & UIAccessibilityTraitButton))
        return NO;
    NSString* name = NFBControlIdentity(view);
    if ([name containsString:@"xenhance"] || [view isKindOfClass:XEnhanceVideoRowAction.class])
        return NO;
    return [name containsString:@"download"] || [name containsString:@"下载"];
}

static NSUInteger NFBVisualNativeCount(UIView* owner);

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

static BOOL NFBIsImmersiveCard(UIView* view) {
    NSString* name = NSStringFromClass(view.class);
    return [name isEqualToString:@"T1TwitterSwift.ImmersiveCardView"] ||
           [name isEqualToString:@"_TtC14T1TwitterSwift17ImmersiveCardView"];
}

static UIView* NFBContainingImmersiveCard(UIView* view) {
    for (UIView* v = view; v; v = v.superview)
        if (NFBIsImmersiveCard(v)) return v;
    return nil;
}

static BOOL NFBIsKnownPlayerToolbar(UIView* view) {
    NSString* name = NSStringFromClass(view.class);
    return [name containsString:@"VideoControlsView"] || [name containsString:@"BottomBarControls"];
}

static BOOL NFBVisibleInWindow(UIView* view) {
    UIWindow* window = view.window;
    if (!window || window.hidden) return NO;
    CGRect rect = [view convertRect:view.bounds toView:window];
    if (CGRectIsEmpty(rect)) return NO;
    CGRect clipped = CGRectIntersection(window.bounds, rect);
    for (UIView* v = view; v && v != window; v = v.superview) {
        if (v.hidden || v.alpha <= 0.01) return NO;
        if (v.clipsToBounds && v != view)
            clipped = CGRectIntersection(clipped, [v convertRect:v.bounds toView:window]);
    }
    return !CGRectIsNull(clipped) && !CGRectIsEmpty(clipped) &&
           CGRectGetWidth(clipped) >= CGRectGetWidth(rect) * .6 &&
           CGRectGetHeight(clipped) >= CGRectGetHeight(rect) * .6;
}

// Bounded search inside a single immutable card identity. A back button or
// generic card is only a diagnostic anchor; it is never an insertion target.
static UIView* NFBUniqueCardToolbar(UIView* card, BOOL* limited, NSUInteger* count) {
    if (limited) *limited = NO;
    if (count) *count = 0;
    if (!NFBIsImmersiveCard(card) || !NFBVisibleInWindow(card)) return nil;
    NSMutableArray<UIView*>* queue = [NSMutableArray arrayWithObject:card];
    NSMutableArray<UIView*>* inner = [NSMutableArray new];
    NSMutableArray<UIView*>* outer = [NSMutableArray new];
    BOOL truncated = NO;
    for (NSUInteger i = 0; i < queue.count; i++) {
        UIView* view = queue[i];
        if (view != card && (NFBIsImmersiveCard(view) || view.hidden || view.alpha <= 0.01 ||
                             !view.window)) continue;
        if (NFBIsKnownPlayerToolbar(view) && NFBVisibleInWindow(view) &&
            CGRectGetHeight(view.bounds) <= 90 && CGRectGetWidth(view.bounds) >= 64) {
            if ([NSStringFromClass(view.class) containsString:@"VideoControlsView"]) [inner addObject:view];
            else [outer addObject:view];
        }
        for (UIView* child in view.subviews) {
            if (queue.count >= 192) {
                truncated = YES;
                break;
            }
            [queue addObject:child];
        }
    }
    if (limited) *limited = truncated;
    if (count) *count = inner.count + outer.count;
    if (truncated || inner.count > 1 || outer.count > 1) return nil;
    if (inner.count && outer.count && ![inner.firstObject isDescendantOfView:outer.firstObject])
        return nil;
    return inner.firstObject ?: outer.firstObject;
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
@property (nonatomic, weak) UIView* originalParent;
@property (nonatomic, assign) CGPoint originalCenter;
@property (nonatomic, assign) CGPoint appliedCenter;
@property (nonatomic, assign) CGAffineTransform originalTransform;
@property (nonatomic, assign) CGAffineTransform appliedTransform;
@end
@implementation NFBActionPlacement
@end

static void NFBRevertRowTransform(UIView* row) {
    NSArray<NFBActionPlacement*>* placements = objc_getAssociatedObject(row, &NFBInlineLayoutKey);
    for (NFBActionPlacement* placement in placements) {
        UIView* view = placement.view;
        if (!view || view.superview != placement.originalParent)
            continue;
        // A host relayout/reuse may already have overwritten our geometry.
        if (CGPointEqualToPoint(view.center, placement.appliedCenter))
            view.center = placement.originalCenter;
        if (CGAffineTransformEqualToTransform(view.transform, placement.appliedTransform))
            view.transform = placement.originalTransform;
    }
    objc_setAssociatedObject(row, &NFBInlineLayoutKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void NFBRestoreInlineVideoDownload(UIView* row) {
    if (objc_getAssociatedObject(row, &NFBInlineUpdatingKey)) return;
    NFBRevertRowTransform(row);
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
                    UIView* scope = fullscreen ? (NFBContainingImmersiveCard(current) ?: current) : current;
                    if (!current.window) return;
                    if (fullscreen) {
                        if (!NFBVisualNativeCount(scope)) NFBStartDownload(current, YES);
                    } else {
                        NSArray* bound = objc_getAssociatedObject(current, &NFBInlineRowMediaKey);
                        if (bound.count && [NFBInlineVideos(current) isEqualToArray:bound])
                            NFBStartDownload(current, NO);
                    }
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

@interface NFBInlineStackState : NSObject
@property (nonatomic, weak) UIStackView* stack;
@property (nonatomic, assign) UIStackViewDistribution originalDistribution;
@property (nonatomic, assign) UIStackViewDistribution appliedDistribution;
@property (nonatomic, assign) CGFloat originalSpacing;
@property (nonatomic, assign) CGFloat appliedSpacing;
@end
@implementation NFBInlineStackState
@end
static char NFBInlineStackStateKey;

static void NFBRemoveRowButton(UIView* row, UIButton* button) {
    NFBInlineStackState* state = objc_getAssociatedObject(row, &NFBInlineStackStateKey);
    UIStackView* stack = state.stack;
    if (stack) {
        if (button && [stack.arrangedSubviews containsObject:button]) [stack removeArrangedSubview:button];
        if (stack.distribution == state.appliedDistribution) stack.distribution = state.originalDistribution;
        if (fabs(stack.spacing - state.appliedSpacing) < .01) stack.spacing = state.originalSpacing;
    }
    [button removeFromSuperview];
    objc_setAssociatedObject(row, &NFBInlineStackStateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(row, &NFBInlineRowMediaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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
        stack.bounds.size.width < 28 * (actions.count + 1))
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
    // Let the stack reflow *all* its confirmed action units; do not require
    // a previously empty gap or replace any native button.
    NFBInlineStackState* state = objc_getAssociatedObject(row, &NFBInlineStackStateKey);
    if (state.stack != stack) {
        if (state) NFBRemoveRowButton(row, button);
        state = [NFBInlineStackState new];
        state.stack = stack;
        state.originalDistribution = stack.distribution;
        state.originalSpacing = stack.spacing;
        objc_setAssociatedObject(row, &NFBInlineStackStateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        if (stack.distribution != state.appliedDistribution) state.originalDistribution = stack.distribution;
        if (fabs(stack.spacing - state.appliedSpacing) >= .01) state.originalSpacing = stack.spacing;
    }
    state.appliedDistribution = UIStackViewDistributionFillEqually;
    state.appliedSpacing = MAX(0, MIN(state.originalSpacing,
                                      (CGRectGetWidth(stack.bounds) - 28 * (actions.count + 1)) / actions.count));
    if (stack.distribution != state.appliedDistribution) stack.distribution = state.appliedDistribution;
    if (fabs(stack.spacing - state.appliedSpacing) >= .01) stack.spacing = state.appliedSpacing;
    NSUInteger shareIndex = [stack.arrangedSubviews indexOfObject:shareUnit];
    NSUInteger currentIndex = [stack.arrangedSubviews indexOfObject:button];
    if (currentIndex != NSNotFound && currentIndex + 1 == shareIndex) {
        button.hidden = NO;
        return YES;
    }
    if (currentIndex != NSNotFound) {
        [stack removeArrangedSubview:button];
        [button removeFromSuperview];
    }
    shareIndex = [stack.arrangedSubviews indexOfObject:shareUnit];
    [stack insertArrangedSubview:button atIndex:shareIndex];
    button.hidden = NO;
    return YES;
}

static NSUInteger NFBInlineShareIndex(UIView* row, NSArray<UIView*>* actions, BOOL rtl) {
    NSUInteger share = [actions indexOfObjectPassingTest:^BOOL(UIView* view, NSUInteger idx, BOOL* stop) {
        (void)idx;
        (void)stop;
        return NFBIsShare(view);
    }];
    if (share != NSNotFound) return share;
    // Some newer builds expose the native share control through the row's
    // object getter but omit labels. Match its actual descendant, not a class guess.
    for (NSString* getter in @[@"shareButton", @"shareActionView", @"shareActionButton"]) {
        id candidate = NFBObjectGetter(row, getter);
        if (![candidate isKindOfClass:UIView.class]) continue;
        for (NSUInteger i = 0; i < actions.count; i++)
            if (actions[i] == candidate || [candidate isDescendantOfView:actions[i]] ||
                [actions[i] isDescendantOfView:candidate]) return i;
    }
    // In a recognized status action row, the trailing action is the share
    // position on current X builds. Preserve physical order even when its
    // label is unavailable; never use this inference on an arbitrary view.
    if (NFBIsInlineActionsRow(row) && actions.count >= 3)
        return rtl ? 0 : actions.count - 1;
    return NSNotFound;
}

// Move each complete action unit (icon plus native count/touch container),
// not an inner icon out of its enclosing hit region. Find the deepest
// common parent, then map each action to its unique immediate child.
static NSArray<UIView*>* NFBInlineMovableUnits(UIView* row, NSArray<UIView*>* actions, UIView** commonParent) {
    UIView* common = actions.firstObject.superview;
    while (common && (common == row || [common isDescendantOfView:row])) {
        BOOL all = YES;
        for (UIView* action in actions)
            if (![action isDescendantOfView:common]) {
                all = NO;
                break;
            }
        if (all) break;
        if (common == row) return nil;
        common = common.superview;
    }
    if (!common || (common != row && ![common isDescendantOfView:row])) return nil;
    NSMutableArray<UIView*>* units = [NSMutableArray new];
    for (UIView* action in actions) {
        UIView* unit = action;
        while (unit.superview && unit.superview != common)
            unit = unit.superview;
        if (unit.superview != common || [units containsObject:unit]) return nil;
        [units addObject:unit];
    }
    if (commonParent) *commonParent = common;
    return units;
}

// Prefer a genuine empty slot in the confirmed interaction row before
// considering its existing stack/reflow path. Only position our own button.
static BOOL NFBInstallInAdjacentSlot(UIView* row, NSArray<UIView*>* actions, NSUInteger share,
                                     BOOL rtl, UIButton* button) {
    if (share >= actions.count || actions.count > 12 ||
        objc_getAssociatedObject(row, &NFBInlineStackStateKey))
        return NO;
    UIView* common = nil;
    NSArray<UIView*>* units = NFBInlineMovableUnits(row, actions, &common);
    if (units.count != actions.count || !common)
        return NO;
    CGRect available = CGRectIntersection(row.bounds, [common convertRect:common.bounds toView:row]);
    NFBInlineRect occupied[12], slot;
    for (NSUInteger i = 0; i < units.count; i++)
        occupied[i] = NFBInlineRectFromCGRect([units[i] convertRect:units[i].bounds toView:row]);
    if (!NFBFindAdjacentDownloadSlot(NFBInlineRectFromCGRect(available), occupied, units.count,
                                     occupied[share], rtl, &slot))
        return NO;
    if (button.superview != row) [row addSubview:button];
    button.frame = CGRectMake(slot.x, slot.y, slot.width, slot.height);
    button.hidden = NO;
    [row bringSubviewToFront:button];
    return YES;
}

static BOOL NFBApplyExpandedRow(UIView* row, NSArray<UIView*>* actions, NSUInteger insertion,
                                UIButton* button) {
    if (actions.count < 2 || actions.count > 12 || insertion > actions.count) return NO;
    UIView* common = nil;
    NSArray<UIView*>* units = NFBInlineMovableUnits(row, actions, &common);
    if (units.count != actions.count) return NO;
    CGRect available = CGRectIntersection(row.bounds, [common convertRect:common.bounds toView:row]);
    NFBInlineRect original[12], expanded[13];
    for (NSUInteger i = 0; i < units.count; i++)
        original[i] = NFBInlineRectFromCGRect([units[i] convertRect:units[i].bounds toView:row]);
    if (!NFBPlanExpandedActions(NFBInlineRectFromCGRect(available), original, units.count, insertion, expanded))
        return NO;
    NSMutableArray<NFBActionPlacement*>* placements = [NSMutableArray new];
    // Plan the entire row before writing a single native property.
    for (NSUInteger i = 0; i < units.count; i++) {
        UIView* action = units[i];
        UIView* parent = action.superview;
        if (!parent || ![action isDescendantOfView:row]) return NO;
        NFBInlineRect target = expanded[i < insertion ? i : i + 1];
        CGFloat scale = MIN(1, target.width / original[i].width);
        scale = MIN(scale, target.height / original[i].height);
        if (!isfinite(scale) || scale <= 0) return NO;
        CGPoint sourceMid = [row convertPoint:CGPointMake(original[i].x + original[i].width / 2,
                                                          original[i].y + original[i].height / 2)
                                       toView:parent];
        CGPoint targetMid = [row convertPoint:CGPointMake(target.x + target.width / 2,
                                                          target.y + target.height / 2)
                                       toView:parent];
        NFBActionPlacement* placement = [NFBActionPlacement new];
        placement.view = action;
        placement.originalParent = parent;
        placement.originalCenter = action.center;
        placement.originalTransform = action.transform;
        placement.appliedCenter = CGPointMake(action.center.x + targetMid.x - sourceMid.x,
                                              action.center.y + targetMid.y - sourceMid.y);
        placement.appliedTransform = CGAffineTransformScale(action.transform, scale, scale);
        [placements addObject:placement];
    }
    const NFBInlineRect slot = expanded[insertion];
    objc_setAssociatedObject(row, &NFBInlineLayoutKey, placements, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [UIView performWithoutAnimation:^{
        for (NFBActionPlacement* placement in placements) {
            placement.view.transform = placement.appliedTransform;
            placement.view.center = placement.appliedCenter;
        }
        if (button.superview != row) [row addSubview:button];
        button.frame = CGRectMake(slot.x, slot.y, slot.width, slot.height);
        button.hidden = NO;
        [row bringSubviewToFront:button];
    }];
    return YES;
}

void NFBUpdateInlineVideoDownload(UIView* row) {
    if (![NSThread isMainThread] || objc_getAssociatedObject(row, &NFBInlineUpdatingKey) || objc_getAssociatedObject(row, &NFBVisualPreviewKey))
        return;
    objc_setAssociatedObject(row, &NFBInlineUpdatingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NFBRevertRowTransform(row);
        UIButton* button = objc_getAssociatedObject(row, &NFBInlineDownloadButtonKey);
        NSArray* media = [BHTSettings boolForKey:@"download_videos"] && row.window && !row.hidden &&
                                 !CGRectIsEmpty(row.bounds)
                             ? NFBInlineVideos(row)
                             : @[];
        __block BOOL factoryOwnsRow = NO;
        EnumerateSubviewsRecursively(row, ^(UIView* view) {
            if (![view isKindOfClass:XEnhanceVideoRowAction.class])
                return;
            XEnhanceVideoRowAction* action = (XEnhanceVideoRowAction*)view;
            action.actionRow = row;
            BOOL available = media.count > 0;
            if (action.enabled != available)
                action.enabled = available;
            if (action.hidden == available)
                action.hidden = !available;
            if (action.enabled && NFBIsVisibleInRow(action, row))
                factoryOwnsRow = YES;
        });
        if (!media.count || factoryOwnsRow) {
            NFBRemoveRowButton(row, button);
            return;
        }
        NSArray<UIView*>* actions = NFBRowActions(row, button);
        // An unbound factory action is not a functional slot. Avoid counting
        // it again in the manual fallback; it must not block the independent button.
        NSPredicate* native = [NSPredicate predicateWithBlock:^BOOL(UIView* view, NSDictionary* bindings) {
            (void)bindings;
            return ![view isKindOfClass:XEnhanceVideoRowAction.class];
        }];
        actions = [actions filteredArrayUsingPredicate:native];
        if (actions.count < 2 || actions.count > 12) {
            NFBRemoveRowButton(row, button);
            return;
        }
        BOOL rtl = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        NSUInteger share = NFBInlineShareIndex(row, actions, rtl);
        if (share == NSNotFound) {
            NFBRemoveRowButton(row, button);
            return;
        }
        button = NFBDownloadButton(row, NO);
        button.tintColor = actions[share].tintColor ?: UIColor.secondaryLabelColor;
        button.accessibilityLabel = @"下载";
        if (NFBInstallInAdjacentSlot(row, actions, share, rtl, button) ||
            NFBInstallInEqualStack(row, actions, actions[share], button)) {
            objc_setAssociatedObject(row, &NFBInlineRowMediaKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
        if (objc_getAssociatedObject(row, &NFBInlineStackStateKey))
            NFBRemoveRowButton(row, button);
        // Physical left-to-right order: before share in LTR, after it in RTL.
        // No free-space check: reflow all controls into count+1 slots.
        NSUInteger insertion = rtl ? share + 1 : share;
        if (!NFBApplyExpandedRow(row, actions, insertion, button)) {
            NFBRemoveRowButton(row, button);
            return;
        }
        objc_setAssociatedObject(row, &NFBInlineRowMediaKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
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

static BOOL NFBVisualMenuHasDownload(UIMenu* menu);

// Insert only into an existing UIKit primary menu belonging to this post or
// player. Native elements (including native download) are never filtered.
static void NFBUpdatePrimaryMenus(UIView* owner, BOOL fullscreen) {
    NSArray* media = owner.window && [BHTSettings boolForKey:@"download_videos"]
                         ? NFBMediaForOwner(owner, fullscreen)
                         : @[];
    UIView* nativeScope = fullscreen ? (NFBContainingImmersiveCard(owner) ?: owner) : owner;
    BOOL enabled = media.count > 0 && !NFBVisualNativeCount(nativeScope);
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
    // Unknown controls may be playback speed, captions, or settings. Only
    // a recognized More button is an eligible primary-menu owner.
    for (UIButton* button in candidates) {
        UIMenu* menu = button.menu;
        BOOL hasTopAction = NFBIsDownloadAction(menu.children.firstObject);
        UIMenu* cleaned = NFBMenuWithoutDownload(menu);
        BOOL allowEntry = enabled && button == selected && !NFBVisualMenuHasDownload(cleaned);
        if (allowEntry && hasTopAction &&
            [objc_getAssociatedObject(button, &NFBMenuOwnerKey) nonretainedObjectValue] == owner &&
            [objc_getAssociatedObject(button, &NFBMenuMediaKey) isEqual:media])
            continue;
        if (allowEntry) {
            __weak UIView* weakOwner = owner;
            UIAction* action = [UIAction actionWithTitle:NFBPluginDownloadItemTitle()
                                                   image:[UIImage systemImageNamed:@"arrow.down"]
                                              identifier:@"XEnhance.DownloadVideo"
                                                 handler:^(__unused UIAction* sender) {
                                                     UIView* current = weakOwner;
                                                     UIView* scope = fullscreen ? (NFBContainingImmersiveCard(current) ?: current) : current;
                                                     if (current.window && !NFBVisualNativeCount(scope) &&
                                                         [NFBMediaForOwner(current, fullscreen) isEqual:media])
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
    if (![NSThread isMainThread] || objc_getAssociatedObject(controls, &NFBInlineUpdatingKey) || objc_getAssociatedObject(controls, &NFBVisualPreviewKey))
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
        if (!insideBottomBar && ![NSStringFromClass(controls.class) containsString:@"BottomBarControls"])
            NFBUpdatePrimaryMenus(controls, YES);
        UIButton* button = objc_getAssociatedObject(controls, &NFBInlineDownloadButtonKey);
        if (!controls.window || ![BHTSettings boolForKey:@"download_videos"] ||
            !NFBFullscreenVideos(controls).count || controls.hidden || controls.alpha <= 0.01) {
            [button removeFromSuperview];
            return;
        }
        UIView* nativeScope = NFBContainingImmersiveCard(controls) ?: controls;
        if (NFBVisualNativeCount(nativeScope)) {
            // Preserve native visibility and enabled state, including access checks.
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
            [button removeFromSuperview];
            return;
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
    if (![NSThread isMainThread])
        return;
    NFBUpdatePrimaryMenus(bottomBar, YES);
    __block BOOL hasInnerControls = NO;
    EnumerateSubviewsRecursively(bottomBar, ^(UIView* view) {
        if ([NSStringFromClass(view.class) containsString:@"VideoControlsView"])
            hasInnerControls = YES;
    });
    if (!hasInnerControls)
        NFBUpdateFullscreenVideoDownload(bottomBar);
}

void NFBUpdateImmersiveCardDownload(UIView* card) {
    if (![NSThread isMainThread] || !card.window ||
        objc_getAssociatedObject(card, &NFBCardUpdateKey) ||
        ![BHTSettings boolForKey:@"download_videos"]) return;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    NSNumber* previous = objc_getAssociatedObject(card, &NFBCardUpdateTimeKey);
    if (previous && now - previous.doubleValue < .25) return;
    objc_setAssociatedObject(card, &NFBCardUpdateTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView* toolbar = NFBUniqueCardToolbar(card, NULL, NULL);
    if (!toolbar || !NFBFullscreenVideos(toolbar).count) return;
    objc_setAssociatedObject(card, &NFBCardUpdateKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        if ([NSStringFromClass(toolbar.class) containsString:@"BottomBarControls"])
            NFBUpdateFullscreenPrimaryMenu(toolbar);
        else NFBUpdateFullscreenVideoDownload(toolbar);
    } @finally {
        objc_setAssociatedObject(card, &NFBCardUpdateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

NSString* NFBPluginDownloadItemTitle(void) {
    return @"下载";
}

BOOL NFBContainsPluginDownloadItem(NSArray* items) {
    NSString* title = NFBPluginDownloadItemTitle();
    for (id item in items) {
        if ([NFBObjectGetter(item, @"title") isEqual:title])
            return YES;
    }
    return NO;
}

#pragma mark - Opt-in visual debugging (not used by production hooks)

static UIView* NFBTrayScope(UIView* selected) {
    UIView* list = nil;
    for (UIView* view = selected; view && view.window; view = view.superview) {
        NSString* name = NSStringFromClass(view.class);
        if ([name isEqualToString:@"XDesignSystem.ListItems"]) list = view;
        if ([name isEqualToString:@"XDesignSystem.TrayNavigationView"] && list) return view;
        if ([name isEqualToString:@"XDesignSystem.TrayManagerView"] && list) return view;
    }
    return nil;
}

static UIView* NFBVisualDebugOwner(UIView* selected, BOOL* fullscreen) {
    // A detached custom tray is not a post model owner. Never guess its
    // source using the last tapped or currently visible tweet.
    if (NFBTrayScope(selected)) return nil;
    for (UIView* view = selected; view && view.window; view = view.superview) {
        NSString* name = NSStringFromClass(view.class);
        if (NFBIsInlineActionsRow(view)) {
            *fullscreen = NO;
            return view;
        }
        if ([name containsString:@"VideoControlsView"] || [name containsString:@"BottomBarControls"]) {
            *fullscreen = YES;
            return view;
        }
        if (NFBIsImmersiveCard(view)) {
            *fullscreen = YES;
            return NFBUniqueCardToolbar(view, NULL, NULL);
        }
        if (NFBIsStatusView(view)) {
            *fullscreen = NO;
            return view;
        }
    }
    return nil;
}

static UIButton* NFBVisualDebugMenu(UIView* selected, UIView* owner) {
    if (!owner || (selected != owner && ![selected isDescendantOfView:owner])) return nil;
    for (UIView* view = selected; view && view != owner; view = view.superview) {
        if ([view isKindOfClass:UIButton.class] && NFBIsMore(view) && ((UIButton*)view).menu)
            return (UIButton*)view;
    }
    return nil;
}

static NSUInteger NFBVisualNativeCount(UIView* owner) {
    if (!owner) return 0;
    NSMutableArray<UIView*>* queue = [NSMutableArray arrayWithObject:owner];
    NSUInteger count = 0;
    for (NSUInteger i = 0; i < queue.count; i++) {
        UIView* view = queue[i];
        if (NFBIsNativeDownload(view)) count++;
        for (UIView* child in view.subviews) {
            // Do not discard hidden branches: native access checks may hide
            // their controls. A truncated search is not proof of absence.
            if (queue.count >= 512) return NSUIntegerMax;
            [queue addObject:child];
        }
    }
    return count;
}

static BOOL NFBVisualMenuHasDownload(UIMenu* menu) {
    for (UIMenuElement* item in menu.children) {
        if ([item.title.lowercaseString containsString:@"download"] || [item.title containsString:@"下载"])
            return YES;
        if ([item isKindOfClass:UIMenu.class] && NFBVisualMenuHasDownload((UIMenu*)item))
            return YES;
    }
    return NO;
}

BOOL NFBVisualPreviewCurrent(UIView* selected) {
    BOOL full = NO;
    UIView* owner = NFBVisualDebugOwner(selected, &full);
    UIView* scope = full ? (NFBContainingImmersiveCard(owner) ?: owner) : owner;
    if (!owner.window || ![BHTSettings boolForKey:@"download_videos"] || NFBVisualNativeCount(scope))
        return NO;
    UIButton* menu = NFBVisualDebugMenu(selected, owner);
    NSArray* expected = menu ? objc_getAssociatedObject(menu, &NFBVisualMenuPreviewKey) : objc_getAssociatedObject(owner, &NFBVisualPreviewKey);
    return expected.count && [NFBMediaForOwner(owner, full) isEqual:expected];
}

static NSString* NFBVisualSemantic(UIView* view) {
    if (NFBIsNativeDownload(view)) return @"native-download";
    if ([view isKindOfClass:XEnhanceVideoRowAction.class] ||
        [view.accessibilityIdentifier hasPrefix:@"XEnhance."]) return @"plugin-control";
    if (NFBIsShare(view)) return @"share";
    if (NFBIsMore(view)) return @"more";
    NSString* identity = NFBControlIdentity(view);
    if ([identity containsString:@"bookmark"] || [identity containsString:@"收藏"]) return @"bookmark";
    if ([identity containsString:@"backbutton"] || [identity containsString:@"返回"]) return @"back";
    if ([view isKindOfClass:UILabel.class]) {
        NSString* title = [((UILabel*)view).text lowercaseString];
        if ([title isEqualToString:@"下载"] || [title isEqualToString:@"下载视频"] ||
            [title isEqualToString:@"download"] || [title isEqualToString:@"download video"]) return @"download-label";
    }
    if ([view isKindOfClass:UIControl.class]) return @"control";
    return @"";
}

// Only selectors and their ABI encodings. Do not invoke unverified Tray
// methods, export private model contents, or construct a Swift ListRow.
static NSArray* NFBVisualMethodEvidence(Class cls) {
    NSMutableArray* result = [NSMutableArray new];
    for (Class c = cls; c && c != UIView.class && c != NSObject.class && result.count < 24; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        Method* methods = class_copyMethodList(c, &count);
        for (unsigned int i = 0; i < count && result.count < 24; i++) {
            NSString* name = NSStringFromSelector(method_getName(methods[i]));
            NSString* lower = name.lowercaseString;
            if (!([lower containsString:@"model"] || [lower containsString:@"action"] ||
                  [lower containsString:@"item"] || [lower containsString:@"config"] ||
                  [lower containsString:@"delegate"] || [lower containsString:@"source"])) continue;
            const char* encoding = method_getTypeEncoding(methods[i]);
            [result addObject:@{@"class": NSStringFromClass(c), @"selector": name, @"types": encoding ? [NSString stringWithUTF8String:encoding] ?: @"" : @""}];
        }
        free(methods);
    }
    return result;
}

NSDictionary* NFBVisualDebugEvidence(UIView* selected) {
    if (!NSThread.isMainThread || !selected.window) return @{};
    UIView* tray = NFBTrayScope(selected);
    UIView* card = NFBContainingImmersiveCard(selected);
    BOOL full = NO;
    UIView* owner = NFBVisualDebugOwner(selected, &full);
    UIView* scope = tray ?: card             ?
                        : owner              ?
                        : selected.superview ?
                                             : selected;
    NSString* context = tray ? @"tray" : card ? @"immersive-card"
                                     : owner  ? (full ? @"fullscreen-toolbar" : NFBIsInlineActionsRow(owner) ? @"inline-actions"
                                                                                                             : @"status")
                                              : @"unresolved";
    NSMutableArray* rows = [NSMutableArray new];
    NSMutableArray* interfaces = [NSMutableArray new];
    NSMutableSet* classes = [NSMutableSet new];
    NSMutableArray<UIView*>* queue = [NSMutableArray arrayWithObject:scope];
    BOOL limited = NO;
    NSUInteger nativeLabels = 0;
    for (NSUInteger i = 0; i < queue.count; i++) {
        UIView* view = queue[i];
        NSString* name = NSStringFromClass(view.class);
        NSString* semantic = NFBVisualSemantic(view);
        BOOL interesting = view == selected || view == scope || view == owner ||
                           [name hasPrefix:@"XDesignSystem."] || [name containsString:@"Immersive"] ||
                           NFBIsKnownPlayerToolbar(view) || NFBIsInlineActionsRow(view) ||
                           [view isKindOfClass:UITableView.class] || semantic.length;
        if ([semantic isEqualToString:@"download-label"]) nativeLabels++;
        if (interesting && rows.count < 80) {
            [rows addObject:@{@"class": name,
                              @"parent": view.superview ? NSStringFromClass(view.superview.class) : @"",
                              @"frame": NSStringFromCGRect([view convertRect:view.bounds toView:scope]),
                              @"hidden": @(view.hidden),
                              @"alpha": @(view.alpha),
                              @"interactive": @(view.userInteractionEnabled),
                              @"visible": @(NFBVisibleInWindow(view)),
                              @"semantic": semantic,
                              @"hasUIKitMenu": @([view isKindOfClass:UIButton.class] && ((UIButton*)view).menu != nil)}];
        }
        BOOL contractCandidate = ([name hasPrefix:@"XDesignSystem."] || [name containsString:@"Immersive"] ||
                                  NFBIsKnownPlayerToolbar(view) || NFBIsInlineActionsRow(view));
        if (contractCandidate && classes.count < 12 && ![classes containsObject:name]) {
            [classes addObject:name];
            [interfaces addObjectsFromArray:NFBVisualMethodEvidence(view.class)];
        }
        for (UIView* child in view.subviews) {
            if (queue.count >= 192) {
                limited = YES;
                break;
            }
            [queue addObject:child];
        }
    }
    NSUInteger toolbarCount = 0;
    BOOL toolbarLimited = NO;
    if (card) {
        NFBUniqueCardToolbar(card, &toolbarLimited, &toolbarCount);
    }
    NSUInteger native = owner ? NFBVisualNativeCount(full ? (card ?: owner) : owner) : 0;
    NSArray* media = owner ? NFBMediaForOwner(owner, full) : nil;
    return @{@"context": context,
             @"scopeClass": NSStringFromClass(scope.class),
             @"ownerClass": owner ? NSStringFromClass(owner.class) : @"",
             @"ownerFrame": owner ? NSStringFromCGRect([owner convertRect:owner.bounds toView:selected.window]) : @"",
             @"modelBound": @(media.count > 0),
             @"videoCount": @(media.count),
             @"nativeControls": @(native == NSUIntegerMax ? 0 : native),
             @"nativeScanLimited": @(native == NSUIntegerMax),
             @"nativeDownloadLabels": @(nativeLabels),
             @"toolbarCandidates": @(toolbarCount),
             @"toolbarScanLimited": @(toolbarLimited),
             @"scanLimited": @(limited),
             @"visited": @(queue.count),
             @"controls": rows,
             @"runtimeSignatures": interfaces,
             @"trayMutationVerified": @NO};
}

NSString* NFBInspectTarget(UIView* selected) {
    BOOL full = NO;
    UIView* owner = NFBVisualDebugOwner(selected, &full);
    if (NFBTrayScope(selected))
        return @"已识别 X 原生 Tray 菜单；缺少本次菜单的数据模型绑定，已记录结构，暂不注入";
    if (!owner && NFBContainingImmersiveCard(selected))
        return @"已识别全屏卡片；未找到唯一可见操作栏，已记录卡片控件";
    if (!owner)
        return @"未识别下载宿主，请点选帖子操作栏、更多或全屏工具栏";
    NSArray* media = NFBMediaForOwner(owner, full);
    NSArray* actions = NFBRowActions(owner, objc_getAssociatedObject(owner, &NFBInlineDownloadButtonKey));
    UIButton* menu = NFBVisualDebugMenu(selected, owner);
    NSUInteger native = NFBVisualNativeCount(full ? (NFBContainingImmersiveCard(owner) ?: owner) : owner);
    NSString* nativeLabel = native == NSUIntegerMax ? @"扫描受限" : [NSString stringWithFormat:@"%lu", (unsigned long)native];
    return [NSString stringWithFormat:@"%@ · 视频=%lu · 控件=%lu · 原生下载=%@ · 一级菜单=%@",
                                      full ? @"全屏" : (NFBIsInlineActionsRow(owner) ? @"帖子底栏" : @"帖子"),
                                      (unsigned long)media.count, (unsigned long)actions.count, nativeLabel,
                                      menu ? (NFBIsDownloadAction(menu.menu.children.firstObject) ? @"已存在" : @"可检查") : @"未命中"];
}

dispatch_block_t NFBPreviewTarget(UIView* selected, NSString** message) {
    if (NFBTrayScope(selected)) {
        *message = @"已识别原生 Tray；本次菜单的模型与动作工厂未验证，仅导出诊断，不修改菜单";
        return nil;
    }
    BOOL full = NO;
    UIView* owner = NFBVisualDebugOwner(selected, &full);
    if (!owner && NFBContainingImmersiveCard(selected)) {
        *message = @"全屏卡片已识别，但操作栏为空、不可见或存在歧义";
        return nil;
    }
    NSArray* media = owner ? NFBMediaForOwner(owner, full) : nil;
    if (!owner.window || !media.count || ![BHTSettings boolForKey:@"download_videos"]) {
        *message = @"没有已确认的视频模型，或视频下载开关未开启";
        return nil;
    }
    NSUInteger nativeCount = NFBVisualNativeCount(full ? (NFBContainingImmersiveCard(owner) ?: owner) : owner);
    if (nativeCount) {
        *message = nativeCount == NSUIntegerMax ? @"原生控件扫描受限，无法确认安全空位" : @"原生下载控件存在（包括隐藏状态），保留宿主访问检查";
        return nil;
    }
    __weak UIView* weakOwner = owner;
    UIButton* menu = NFBVisualDebugMenu(selected, owner);
    if (menu) {
        UIMenu* original = menu.menu;
        if (NFBMenuWithoutDownload(original) != original) {
            *message = @"菜单已有正式下载入口，不重复添加";
            return nil;
        }
        if (NFBVisualMenuHasDownload(original)) {
            *message = @"检测到原生下载，保留原生访问检查";
            return nil;
        }
        UIAction* action = [UIAction actionWithTitle:@"下载"
                                               image:[UIImage systemImageNamed:@"arrow.down"]
                                          identifier:@"XEnhance.VisualDebug.Download"
                                             handler:^(__unused UIAction* sender) {
                                                 UIView* current = weakOwner;
                                                 if (current.window && !NFBVisualNativeCount(full ? (NFBContainingImmersiveCard(current) ?: current) : current) &&
                                                     [NFBMediaForOwner(current, full) isEqual:media])
                                                     NFBStartDownload(current, full);
                                             }];
        UIMenu* applied = [original menuByReplacingChildren:[@[action] arrayByAddingObjectsFromArray:original.children]];
        objc_setAssociatedObject(menu, &NFBVisualMenuPreviewKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        menu.menu = applied;
        __weak UIButton* weakMenu = menu;
        *message = @"一级菜单临时入口已安装，点击更多验证";
        return ^{
            UIButton* current = weakMenu;
            if (current) objc_setAssociatedObject(current, &NFBVisualMenuPreviewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (current.menu == applied)
                current.menu = original;
            else if ([current.menu.children containsObject:action]) {
                NSMutableArray* children = [current.menu.children mutableCopy];
                [children removeObjectIdenticalTo:action];
                current.menu = [current.menu menuByReplacingChildren:children];
            }
        };
    }
    if (!full && !NFBIsInlineActionsRow(owner)) {
        *message = @"请直接点选帖子底部操作栏或更多按钮";
        return nil;
    }
    UIButton* production = objc_getAssociatedObject(owner, &NFBInlineDownloadButtonKey);
    if (production.superview) {
        *message = @"正式下载控件已挂载，不叠加预览";
        return nil;
    }
    NSArray<UIView*>* actions = NFBRowActions(owner, nil);
    if (actions.count < 2 || actions.count > 64 || CGRectGetHeight(owner.bounds) > 90) {
        *message = @"无法确认操作栏布局";
        return nil;
    }
    for (UIView* action in actions) {
        if (NFBIsNativeDownload(action) || [action isKindOfClass:XEnhanceVideoRowAction.class]) {
            *message = @"已有原生或正式下载按钮，保留其状态";
            return nil;
        }
    }
    BOOL rtl = owner.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGRect slot = CGRectZero;
    if (full) {
        NFBInlineRect occupied[64], placement;
        for (NSUInteger i = 0; i < actions.count; i++)
            occupied[i] = NFBInlineRectFromCGRect(CGRectInset([actions[i] convertRect:actions[i].bounds toView:owner], -2, -2));
        CGFloat center = CGRectGetMidY([actions.lastObject convertRect:actions.lastObject.bounds toView:owner]);
        if (NFBFindInlineDownloadSlot(NFBInlineRectFromCGRect(owner.bounds), occupied, actions.count, center, rtl, &placement))
            slot = CGRectMake(placement.x, placement.y, placement.width, placement.height);
    } else {
        NSUInteger index = [actions indexOfObjectPassingTest:^BOOL(UIView* view, NSUInteger idx, BOOL* stop) {
            return NFBIsShare(view);
        }];
        if (index != NSNotFound) {
            CGRect share = [actions[index] convertRect:actions[index].bounds toView:owner];
            CGFloat edge = rtl ? CGRectGetMaxX(share) : CGRectGetMinX(share);
            CGFloat other = rtl ? CGRectGetMaxX(owner.bounds) : CGRectGetMinX(owner.bounds);
            if ((!rtl && index > 0) || (rtl && index + 1 < actions.count)) {
                UIView* neighbor = actions[rtl ? index + 1 : index - 1];
                CGRect rect = [neighbor convertRect:neighbor.bounds toView:owner];
                other = rtl ? CGRectGetMinX(rect) : CGRectGetMaxX(rect);
            }
            CGFloat gap = rtl ? other - edge : edge - other;
            if (gap >= 32) {
                CGFloat width = MIN(44, gap);
                slot = CGRectMake(rtl ? edge : edge - width, CGRectGetMinY(owner.bounds), width, MIN(44, CGRectGetHeight(owner.bounds)));
            }
        }
    }
    if (CGRectIsEmpty(slot)) {
        *message = @"没有独立安全空位（记录布局，不移动原生按钮）";
        return nil;
    }
    UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.accessibilityLabel = @"下载";
    button.accessibilityIdentifier = @"XEnhance.VisualDebug.Preview";
    [button setImage:[UIImage systemImageNamed:@"arrow.down"] forState:UIControlStateNormal];
    button.tintColor = actions.lastObject.tintColor ?: UIColor.labelColor;
    button.frame = slot;
    [button addAction:[UIAction actionWithHandler:^(__unused UIAction* action) {
                UIView* current = weakOwner;
                if (current.window && !NFBVisualNativeCount(full ? (NFBContainingImmersiveCard(current) ?: current) : current) &&
                    [NFBMediaForOwner(current, full) isEqual:media])
                    NFBStartDownload(current, full);
            }]
        forControlEvents:UIControlEventTouchUpInside];
    objc_setAssociatedObject(owner, &NFBVisualPreviewKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [owner addSubview:button];
    *message = @"临时下载按钮已安装；点击验证，撤销即移除";
    return ^{
        [button removeFromSuperview];
        UIView* current = weakOwner;
        if (current)
            objc_setAssociatedObject(current, &NFBVisualPreviewKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    };
}
