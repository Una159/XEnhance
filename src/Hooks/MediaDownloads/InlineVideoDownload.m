#import "InlineVideoDownload.h"
#import <stdlib.h>
#import <string.h>
#import <substrate.h>
#import "../HookHelpers.h"
#import "DownloadInlineButton.h"
#import "InlineDownloadLayout.h"

static const CGFloat NFBVideoDownloadIconSize = 16.0;

static char NFBInlineDownloadButtonKey;
static char NFBInlineDownloadHandlerKey;
static char NFBInlineLayoutKey;
static char NFBInlineRowMediaKey;
static char NFBInlineUpdatingKey;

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

static void NFBInstallNativeMenu(UIButton* button) API_AVAILABLE(ios(15.0));

// Keep UIKit's touch tracking and primary menu intact. Only our two custom
// buttons opt out of the automatic pressed-image and inherited tint dimming.
static void NFBSetDownloadImage(UIButton* button, UIImage* image) {
    button.tintAdjustmentMode = UIViewTintAdjustmentModeNormal;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    button.adjustsImageWhenHighlighted = NO;
#pragma clang diagnostic pop
    [button setImage:image
            forState:UIControlStateNormal];
    [button setImage:image forState:UIControlStateHighlighted];
}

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
    CGFloat side = MAX(8, MIN(NFBVideoDownloadIconSize, MIN(size.width, size.height)));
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
    UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:MIN(self.symbolSide, NFBVideoDownloadIconSize)
                                                                                         weight:UIImageSymbolWeightMedium];
    NFBSetDownloadImage(self, [UIImage systemImageNamed:@"arrow.down" withConfiguration:config]);
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.symbolSide = 19;
        self.accessibilityIdentifier = @"XEnhance.FactoryVideoDownload";
        self.accessibilityLabel = [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitButton;
        if (@available(iOS 15.0, *)) {
            NFBInstallNativeMenu(self);
        } else {
            [self addTarget:self action:@selector(xenhanceTapped:) forControlEvents:UIControlEventTouchUpInside];
        }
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
    CGFloat side = MAX(0, MIN(MIN(self.symbolSide, NFBVideoDownloadIconSize),
                              MIN(rect.size.width, rect.size.height)));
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
    [self.downloadHandler presentInlineOptions:media];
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

static BOOL NFBImmersiveRow(UIView* row) {
    return [NSStringFromClass(row.class) isEqualToString:@"T1TwitterSwift.ImmersiveActionsStackView"];
}

static NSArray* NFBInlineVideos(UIView* row) {
    if (NFBImmersiveRow(row)) {
        // Only accept a unique video from this stack's own card.
        for (UIView* node = row; node; node = node.superview) {
            NSString* name = NSStringFromClass(node.class);
            BOOL card = [name isEqualToString:@"T1TwitterSwift.ImmersiveCardView"];
            if (node == row || card || [name isEqualToString:@"T1TwitterSwift.ImmersiveEngagementActionsPluginView"]) {
                NSArray* local = NFBVideosFromModel(node, 0);
                if (local.count) return local.count == 1 ? local : @[];
            }
            if (card) break;
        }
        return @[];
    }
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

static char NFBMutedActionAlphaKey;

static BOOL NFBIsVisibleInRow(UIView* view, UIView* row) {
    if (!view || ![view isDescendantOfView:row])
        return NO;
    for (UIView* v = view; v && v != row; v = v.superview) {
        if (v.hidden || (v.alpha <= 0.01 && !objc_getAssociatedObject(v, &NFBMutedActionAlphaKey)))
            return NO;
    }
    CGRect frame = [view convertRect:view.bounds toView:row];
    return frame.size.width > 0 && frame.size.height > 0 && CGRectIntersectsRect(row.bounds, frame);
}

static BOOL NFBMatchesInlineMedia(NSArray* bound, NSArray* live) {
    if (!bound.count || bound.count != live.count)
        return NO;
    for (NSUInteger i = 0; i < live.count; i++) {
        TFSTwitterEntityMedia* previous = bound[i];
        TFSTwitterEntityMedia* current = live[i];
        if (previous == current)
            continue;
        if (previous.mediaType != current.mediaType)
            return NO;
        // A refreshed model can wrap the same video in a new entity.
        NSMutableSet* urls = [NSMutableSet new];
        for (TFSTwitterEntityMediaVideoVariant* variant in previous.videoInfo.variants)
            if (variant.url.length)
                [urls addObject:variant.url];
        BOOL matched = NO;
        for (TFSTwitterEntityMediaVideoVariant* variant in current.videoInfo.variants) {
            if (variant.url.length && [urls containsObject:variant.url]) {
                matched = YES;
                break;
            }
        }
        if (!matched)
            return NO;
    }
    return YES;
}

static BOOL NFBStartDownload(UIView* owner, NSArray* media) {
    if (![BHTSettings boolForKey:@"download_videos"] || !owner.window)
        return NO;
    if (!media.count)
        return NO;
    DownloadInlineButton* handler = objc_getAssociatedObject(owner, &NFBInlineDownloadHandlerKey);
    if (!handler) {
        handler = [DownloadInlineButton new];
        objc_setAssociatedObject(owner, &NFBInlineDownloadHandlerKey, handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [handler presentInlineOptions:media];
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

static void NFBRestorePlacements(UIView* row) {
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

static void NFBRevertRowTransform(UIView* row) {
    if (NFBImmersiveRow(row)) {
        [UIView performWithoutAnimation:^{
            NFBRestorePlacements(row);
        }];
    } else {
        NFBRestorePlacements(row);
    }
}

void NFBRestoreInlineVideoDownload(UIView* row) {
    if (objc_getAssociatedObject(row, &NFBInlineUpdatingKey)) return;
    NFBRevertRowTransform(row);
}

@interface NFBInlineTapButton : UIButton
@property (nonatomic, weak) UIView* rowOwner;
@property (nonatomic, copy) NSArray* pressedMedia;
@end

static NSArray* NFBMenuMedia(UIButton* button) {
    if (!button.window || button.hidden || !button.enabled || ![BHTSettings boolForKey:@"download_videos"])
        return nil;
    if ([button isKindOfClass:XEnhanceVideoRowAction.class])
        return [(XEnhanceVideoRowAction*)button xenhanceCurrentMedia];
    UIView* row = ((NFBInlineTapButton*)button).rowOwner;
    if (!row || ![button isDescendantOfView:row]) return nil;
    NSArray* live = NFBInlineVideos(row);
    NSArray* bound = objc_getAssociatedObject(row, &NFBInlineRowMediaKey);
    return NFBMatchesInlineMedia(bound, live) ? live : nil;
}

static void NFBInstallNativeMenu(UIButton* button) {
    __weak UIButton* weakButton = button;
    UIDeferredMenuElement* choices = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^complete)(NSArray<UIMenuElement*>*)) {
        NSArray* snapshot = [NFBMenuMedia(weakButton) copy];
        if (!snapshot.count) {
            if ([weakButton isKindOfClass:NFBInlineTapButton.class] && NFBImmersiveRow(((NFBInlineTapButton*)weakButton).rowOwner)) {
                [((NFBInlineTapButton*)weakButton).rowOwner setNeedsLayout];
                complete(@[[UIAction actionWithTitle:@"视频信息已变化，点此刷新" image:nil identifier:nil handler:^(__unused UIAction* action) { UIView* owner = ((NFBInlineTapButton*)weakButton).rowOwner; if (owner.window) NFBUpdateInlineVideoDownload(owner); }]]);
            } else {
                complete(@[]);
            }
            return;
        }
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
        NSMutableArray<UIMenuElement*>* items = [NSMutableArray new];
        [snapshot enumerateObjectsUsingBlock:^(id item, NSUInteger index, BOOL* stop) {
            (void)stop;
            TFSTwitterEntityMedia* media = item;
            NSMutableArray<UIMenuElement*>* actions = [NSMutableArray new];
            for (NSUInteger kind = 0; kind < (media.mediaType == 3 ? 2u : 1u); kind++) {
                BOOL audio = kind == 1;
                UIImage* image = [UIImage systemImageNamed:audio ? @"waveform" : @"video"];
                [actions addObject:[UIAction actionWithTitle:(audio ? @"下载音频" : @"下载视频")
                                                       image:image
                                                  identifier:nil
                                                     handler:^(__unused UIAction* action) {
                                                         NSArray* live = NFBMenuMedia(weakButton);
                                                         if (!NFBMatchesInlineMedia(snapshot, live)) {
                                                             [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeWarning];
                                                             [weakButton.superview setNeedsLayout];
                                                             return;
                                                         }
                                                         [[DownloadInlineButton new] downloadInlineMedia:live[index] audioOnly:audio];
                                                     }]];
            }
            if (snapshot.count == 1)
                [items addObjectsFromArray:actions];
            else
                [items addObject:[UIMenu menuWithTitle:[NSString stringWithFormat:@"视频 %lu", (unsigned long)(index + 1)] children:actions]];
        }];
        BOOL batch = snapshot.count > 1 && [BHTSettings boolForKey:@"download_all_videos"];
        for (TFSTwitterEntityMedia* entity in snapshot)
            if (entity.mediaType != 3) batch = NO;
        if (batch) {
            [items insertObject:[UIAction actionWithTitle:@"下载全部视频"
                                                    image:[UIImage systemImageNamed:@"arrow.down.circle"]
                                               identifier:nil
                                                  handler:^(__unused UIAction* action) {
                                                      NSArray* live = NFBMenuMedia(weakButton);
                                                      if (NFBMatchesInlineMedia(snapshot, live))
                                                          [[DownloadInlineButton new] downloadInlineBatch:live];
                                                  }]
                        atIndex:0];
        }
        complete(items);
    }];
    // Keep the glyph outside the view animated by UIKit's menu presentation.
    // The existing owner remains the sole source for media and reuse checks.
    UIButton* trigger = [UIButton buttonWithType:UIButtonTypeCustom];
    trigger.translatesAutoresizingMaskIntoConstraints = NO;
    trigger.backgroundColor = UIColor.clearColor;
    trigger.accessibilityLabel = @"下载";
    trigger.accessibilityIdentifier = @"XEnhance.DownloadMenuTrigger";
    trigger.menu = [UIMenu menuWithTitle:@"" children:@[choices]];
    if (@available(iOS 16.0, *)) {
        // Keep video above audio even when the menu opens upward.
        trigger.preferredMenuElementOrder = UIContextMenuConfigurationElementOrderFixed;
    }
    trigger.showsMenuAsPrimaryAction = YES;
    button.isAccessibilityElement = NO;
    [button addSubview:trigger];
    [NSLayoutConstraint activateConstraints:@[
        [trigger.leadingAnchor constraintEqualToAnchor:button.leadingAnchor],
        [trigger.trailingAnchor constraintEqualToAnchor:button.trailingAnchor],
        [trigger.topAnchor constraintEqualToAnchor:button.topAnchor],
        [trigger.bottomAnchor constraintEqualToAnchor:button.bottomAnchor]
    ]];
}

@implementation NFBInlineTapButton
- (void)inlinePress {
    self.pressedMedia = objc_getAssociatedObject(self.rowOwner, &NFBInlineRowMediaKey);
    NSLog(@"[XEnhance] inline touch down");
}

- (void)inlineCancel {
    self.pressedMedia = nil;
    NSLog(@"[XEnhance] inline touch cancelled");
}

- (void)inlineActivate {
    UIView* row = self.rowOwner;
    NSArray* pressed = self.pressedMedia;
    self.pressedMedia = nil;
    if (!row.window || ![self isDescendantOfView:row] || self.hidden || !self.enabled)
        return;
    NSArray* bound = objc_getAssociatedObject(row, &NFBInlineRowMediaKey);
    NSArray* live = NFBInlineVideos(row);
    if (!NFBMatchesInlineMedia(bound, live) || (pressed && !NFBMatchesInlineMedia(pressed, live))) {
        NSLog(@"[XEnhance] inline media binding changed");
        [row setNeedsLayout];
        return;
    }
    if (NFBStartDownload(row, live))
        NSLog(@"[XEnhance] inline dispatched");
}
@end

static UIButton* NFBDownloadButton(UIView* owner) {
    UIButton* button = objc_getAssociatedObject(owner, &NFBInlineDownloadButtonKey);
    if (!button) {
        NFBInlineTapButton* control = [[NFBInlineTapButton alloc] initWithFrame:CGRectZero];
        control.rowOwner = owner;
        if (@available(iOS 15.0, *)) {
            NFBInstallNativeMenu(control);
        } else {
            [control addTarget:control action:@selector(inlinePress) forControlEvents:UIControlEventTouchDown];
            [control addTarget:control action:@selector(inlineCancel) forControlEvents:UIControlEventTouchCancel | UIControlEventTouchUpOutside];
            [control addTarget:control action:@selector(inlineActivate) forControlEvents:UIControlEventTouchUpInside];
        }
        button = control;
        UIImageSymbolConfiguration* config = [UIImageSymbolConfiguration configurationWithPointSize:NFBVideoDownloadIconSize weight:UIImageSymbolWeightMedium];
        NFBSetDownloadImage(button, [[UIImage systemImageNamed:@"arrow.down" withConfiguration:config] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]);
        button.accessibilityIdentifier = @"XEnhance.InlineVideoDownload";
        button.accessibilityLabel = [[BHTBundle sharedBundle] localizedStringForKey:@"DOWNLOAD_VIDEO_OPTION_TITLE"];
        objc_setAssociatedObject(owner, &NFBInlineDownloadButtonKey, button, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    button.enabled = YES;
    button.userInteractionEnabled = YES;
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
    if (NFBIsInlineActionsRow(row) && actions.count)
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

// Keep share anchored. Move only siblings that collide with the new slot,
// borrowing space from the next gap before moving another native control.
static bool NFBPlanTrailingDownload(NFBInlineRect bounds, const NFBInlineRect* items,
                                    size_t count, size_t insertion, bool rtl, NFBInlineRect* out) {
    if (!items || !out || count < 2 || count > 12 || !NFBInlineRectValid(bounds) ||
        bounds.height < 18 || insertion != (rtl ? 1 : count - 1))
        return false;
    NFBInlineRect share = items[rtl ? 0 : count - 1];
    double mid = share.y + share.height / 2;
    for (size_t i = 0; i < count; ++i) {
        NFBInlineRect r = items[i];
        if (!NFBInlineRectValid(r) || !NFBInlineRectIntersects(bounds, r) ||
            fabs(r.y + r.height / 2 - mid) > 10 ||
            (i && r.x + r.width / 2 <= items[i - 1].x + items[i - 1].width / 2))
            return false;
    }
    double height = fmin(44, bounds.height);
    double y = fmax(bounds.y, fmin(mid - height / 2, bounds.y + bounds.height - height));
    for (int width = 44; width >= 32; --width) {
        double x = rtl ? share.x + share.width + 1 : share.x - width - 1;
        if (x < bounds.x || x + width > bounds.x + bounds.width) continue;
        out[insertion] = (NFBInlineRect){x, y, width, height};
        out[rtl ? 0 : count] = share;
        double edge = rtl ? x + width : x;
        bool fits = true;
        for (size_t step = 1; step < count; ++step) {
            size_t i = rtl ? step : count - 1 - step;
            NFBInlineRect r = items[i];
            r.x = rtl ? fmax(r.x, edge + 1) : fmin(r.x, edge - 1 - r.width);
            if (r.x < fmin(items[i].x, bounds.x) - 0.001 ||
                r.x + r.width > fmax(items[i].x + items[i].width, bounds.x + bounds.width) + 0.001) {
                fits = false;
                break;
            }
            out[rtl ? i + 1 : i] = r;
            edge = rtl ? r.x + r.width : r.x;
        }
        if (fits) return true;
    }
    return false;
}

static bool NFBPlanImmersive(NFBInlineRect bounds, const NFBInlineRect* items, size_t count,
                             bool rtl, NFBInlineRect* out) {
    if ((count != 4 && count != 5) || !NFBInlineRectValid(bounds)) return false;
    double side = bounds.height;
    if (side < 32 || side > 56) return false;
    double gap = side / 5;
    double pill = (bounds.width - (count - 2) * side - count * gap) / 3;
    if (pill < side) return false;
    // Reserve the optional bookmark gap between the counts and download.
    double spare = count == 4 ? fmin(side + gap, 3 * (pill - side)) : 0;
    pill -= spare / 3;
    double x = bounds.x;
    for (size_t i = 0; i <= count; ++i) {
        if (i == (rtl ? 2 : 3)) x += spare;
        double width = (rtl ? count - i : i) < 3 ? pill : side;
        out[i] = (NFBInlineRect){x, bounds.y, width, side};
        x += width + gap;
        if (i < count && (!NFBInlineRectValid(items[i]) || fabs(items[i].height - side) > 2))
            return false;
    }
    return true;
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
    BOOL rtl = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    BOOL immersive = NFBImmersiveRow(row);
    if (immersive) {
        if (!NFBPlanImmersive(NFBInlineRectFromCGRect(available), original, units.count, rtl, expanded))
            return NO;
    } else if (!NFBPlanTrailingDownload(NFBInlineRectFromCGRect(available), original, units.count, insertion, rtl, expanded) &&
               !NFBPlanExpandedActions(NFBInlineRectFromCGRect(available), original, units.count, insertion, expanded))
        return NO;
    NSMutableArray<NFBActionPlacement*>* placements = [NSMutableArray new];
    // Plan the entire row before writing a single native property.
    for (NSUInteger i = 0; i < units.count; i++) {
        UIView* action = units[i];
        UIView* parent = action.superview;
        if (!parent || ![action isDescendantOfView:row]) return NO;
        NFBInlineRect target = expanded[i < insertion ? i : i + 1];
        if (!immersive && target.x == original[i].x && target.y == original[i].y)
            continue;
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
    NFBInlineRect slot = expanded[insertion];
    // Match the adjacent-slot path even when counts or bookmarks change.
    if (!immersive && insertion == actions.count - 1 && row.effectiveUserInterfaceLayoutDirection != UIUserInterfaceLayoutDirectionRightToLeft) {
        NFBInlineRect share = expanded[insertion + 1];
        slot.x = MAX(slot.x, share.x - slot.width - 1);
    } else if (!immersive && insertion == 1 && row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        NFBInlineRect share = expanded[0];
        slot.x = MIN(slot.x, share.x + share.width + 1);
    }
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

static UIColor* NFBActionColor(UIView* share, UIView* first) {
    __block UIColor* icon = nil;
    EnumerateSubviewsRecursively(share, ^(UIView* child) {
        if (icon || child.hidden || ![child isKindOfClass:UIImageView.class]) return;
        UIImageView* image = (UIImageView*)child;
        if (image.image && image.image.renderingMode == UIImageRenderingModeAlwaysTemplate)
            icon = image.tintColor;
    });
    __block UIColor* countColor = nil;
    EnumerateSubviewsRecursively(first, ^(UIView* child) {
        if (!countColor && !child.hidden && [child isKindOfClass:UILabel.class])
            countColor = ((UILabel*)child).textColor;
    });
    UIColor* color = icon ?: (countColor ?: share.tintColor);
    if (color && ![color isEqual:UIColor.systemBlueColor]) return color;
    return [UIColor colorWithDynamicProvider:^UIColor*(UITraitCollection* traits) {
        return traits.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithWhite:0.65 alpha:1] : [UIColor colorWithRed:0.325 green:0.392 blue:0.443 alpha:1];
    }];
}

// Retain native geometry for the download anchor, even with Share hidden.

static NSString* NFBInlinePreferenceKey(UIView* view, BOOL inRow) {
    if ([view isKindOfClass:NFBInlineTapButton.class] || [view isKindOfClass:XEnhanceVideoRowAction.class]) return nil;
    NSString* name = NSStringFromClass(view.class).lowercaseString;
    BOOL native = [name containsString:@"statusinline"] || [name containsString:@"statusaction"] || [name containsString:@"tweetaction"];
    if (!native && !(inRow && [view isKindOfClass:UIControl.class])) return nil;
    if (!NFBIsHostAction(view) && ![name hasSuffix:@"button"]) return nil;
    NSString* identifier = view.accessibilityIdentifier.lowercaseString ?: @"";
    if ([identifier hasPrefix:@"xenhance."]) return nil;
    NSString* identity = [NSString stringWithFormat:@"%@ %@", name, identifier];
    if ([identity containsString:@"replybutton"] || [identifier isEqualToString:@"reply"]) return @"hide_reply_button";
    if ([identity containsString:@"retweetbutton"] || [identity containsString:@"repostbutton"] || [identifier isEqualToString:@"retweet"] || [identifier isEqualToString:@"repost"]) return @"hide_retweet_button";
    if ([identity containsString:@"favoritebutton"] || [identity containsString:@"likebutton"] || [identifier isEqualToString:@"like"] || [identifier isEqualToString:@"favorite"]) return @"hide_favorite_button";
    if ([identity containsString:@"sharebutton"] || [identifier isEqualToString:@"share"]) return @"hide_share_button";
    return nil;
}

static void NFBApplyInlineActionPreferences(UIView* row) {
    BOOL focal = [row isKindOfClass:objc_getClass("T1TweetDetailsFocalStatusView")] || [row isKindOfClass:objc_getClass("T1ConversationFocalStatusView")];
    UIView* status = focal ? row : NFBContainingStatusView(row.superview);
    BOOL scoped = status != nil;
    BOOL focalStatus = [status isKindOfClass:objc_getClass("T1TweetDetailsFocalStatusView")] || [status isKindOfClass:objc_getClass("T1ConversationFocalStatusView")];
    if (NFBImmersiveRow(row)) return;
    for (UIView* parent = row; parent; parent = parent.superview) {
        NSString* name = NSStringFromClass(parent.class).lowercaseString;
        if ([name containsString:@"immersive"] || [name containsString:@"fullscreen"]) {
            scoped = NO;
            break;
        }
        // The focal post in a comments sheet owns its own action row.
        // An enclosing video presentation must not override its preferences.
        if (focalStatus && parent == status) break;
    }
    EnumerateSubviewsRecursively(row, ^(UIView* view) {
        NSString* key = NFBInlinePreferenceKey(view, !focal);
        if (!key) return;
        if (NFBContainingStatusView(view) != status) return;
        BOOL allowed = scoped;
        for (UIView* parent = view.superview; parent && parent != row; parent = parent.superview) {
            NSString* name = NSStringFromClass(parent.class).lowercaseString;
            if ([name containsString:@"immersive"] || [name containsString:@"fullscreen"] || [name containsString:@"quote"] || [name containsString:@"embedded"]) allowed = NO;
        }
        NSNumber* original = objc_getAssociatedObject(view, &NFBMutedActionAlphaKey);
        if (allowed && [BHTSettings boolForKey:key]) {
            if (view.alpha > 0.01) {
                objc_setAssociatedObject(view, &NFBMutedActionAlphaKey, @(view.alpha),
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                view.alpha = 0;
            }
        } else if (original) {
            if (view.alpha == 0) view.alpha = original.doubleValue;
            objc_setAssociatedObject(view, &NFBMutedActionAlphaKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    });
}

// Native frames are sorted left to right. Use the trailing free interval
// without imposing the tall-row minimum on compact tweet action bars.
static bool NFBCompactDownloadSlot(NFBInlineRect bounds, const NFBInlineRect* items, size_t count, bool rtl, NFBInlineRect* slot) {
    if (!slot || !NFBInlineRectValid(bounds) || bounds.height < 18 || bounds.width > 2000 || count > 12 || (count && !items))
        return false;
    double edge = bounds.x;
    double end = bounds.x + bounds.width;
    bool found = false;
    for (size_t i = 0; i <= count; i++) {
        if (i < count && !NFBInlineRectValid(items[i])) return false;
        double limit = i == count ? end : fmin(end, items[i].x);
        double width = fmin(44, limit - edge);
        if (width >= 32) {
            double height = fmin(44, bounds.height);
            *slot = (NFBInlineRect){rtl ? edge : limit - width, bounds.y + (bounds.height - height) / 2, width, height};
            found = true;
            if (rtl) break;
        }
        if (i < count) edge = fmax(edge, items[i].x + items[i].width);
    }
    return found;
}

static void NFBStabilizeVideoCounts(UIView* row, NSArray<UIView*>* units, BOOL rtl) {
    if (units.count != 4 && units.count != 5) return;
    BOOL paging = NO;
    for (UIView* parent = row.superview; parent; parent = parent.superview) {
        if (![parent isKindOfClass:UIScrollView.class]) continue;
        UIScrollView* scroll = (UIScrollView*)parent;
        if ((scroll.dragging || scroll.decelerating) && scroll.contentSize.height > scroll.bounds.size.height) {
            paging = YES;
            break;
        }
    }
    if (!paging) return;
    for (NSUInteger i = 0; i < 3; i++) {
        UIView* action = units[rtl ? units.count - 1 - i : i];
        EnumerateSubviewsRecursively(action, ^(UIView* child) {
            if (![child isKindOfClass:UILabel.class] || child.hidden || child.alpha <= .01) return;
            UILabel* label = (UILabel*)child;
            if (!label.text.length || [label.text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet].location == NSNotFound) return;
            // Keep the live text and the host's final opacity. Never unhide an outgoing label.
            if ([label.layer animationForKey:@"opacity"]) [label.layer removeAnimationForKey:@"opacity"];
        });
    }
}

void NFBUpdateInlineVideoDownload(UIView* row) {
    if (![NSThread isMainThread] || objc_getAssociatedObject(row, &NFBInlineUpdatingKey))
        return;
    objc_setAssociatedObject(row, &NFBInlineUpdatingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NFBApplyInlineActionPreferences(row);
        NFBRevertRowTransform(row);
        UIButton* button = objc_getAssociatedObject(row, &NFBInlineDownloadButtonKey);
        NSArray* media = [BHTSettings boolForKey:@"download_videos"] && row.window && !row.hidden &&
                                 !CGRectIsEmpty(row.bounds)
                             ? NFBInlineVideos(row)
                             : @[];
        if (NFBImmersiveRow(row)) {
            NSMutableArray<UIView*>* units = [NSMutableArray array];
            for (UIView* child in row.subviews) {
                if ([NSStringFromClass(child.class) isEqualToString:@"T1TwitterSwift.ImmersiveActionView"] &&
                    !child.hidden && !CGRectIsEmpty(child.bounds))
                    [units addObject:child];
            }
            [units sortUsingComparator:^NSComparisonResult(UIView* a, UIView* b) {
                return [@(a.center.x) compare:@(b.center.x)];
            }];
            BOOL reverse = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
            UIView* trailing = reverse ? units.firstObject : units.lastObject;
            __block BOOL hasShare = trailing && NFBIsShare(trailing);
            if (trailing && !hasShare) {
                EnumerateSubviewsRecursively(trailing, ^(UIView* child) {
                    if (NFBIsShare(child)) hasShare = YES;
                });
            }
            if (hasShare) NFBStabilizeVideoCounts(row, units, reverse);
            if (!media.count || units.count < 4 || units.count > 5 || !hasShare) {
                NFBRemoveRowButton(row, button);
                return;
            }
            button = NFBDownloadButton(row);
            button.tintColor = UIColor.whiteColor;
            button.backgroundColor = [UIColor colorWithWhite:1 alpha:.10];
            button.layer.cornerRadius = CGRectGetHeight(row.bounds) / 2;
            button.accessibilityLabel = @"下载";
            if (!NFBApplyExpandedRow(row, units, reverse ? 1 : units.count - 1, button)) {
                NFBRemoveRowButton(row, button);
                return;
            }
            objc_setAssociatedObject(row, &NFBInlineRowMediaKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return;
        }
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
        BOOL rtl = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        if ((!actions.count && !NFBIsInlineActionsRow(row)) || actions.count > 12) {
            NFBRemoveRowButton(row, button);
            return;
        }
        // A muted native action still occupies its original frame. Host the menu
        // directly on the row so it never inherits the native control's alpha.
        UIView* vacant = nil;
        NFBInlineRect occupied[12];
        NSUInteger count = 0;
        for (UIView* action in actions) {
            if (objc_getAssociatedObject(action, &NFBMutedActionAlphaKey) && action.alpha <= .01) {
                if (!vacant || !rtl) vacant = action;
                continue;
            }
            occupied[count++] = NFBInlineRectFromCGRect([action convertRect:action.bounds toView:row]);
        }
        NSUInteger share = NFBInlineShareIndex(row, actions, rtl);
        if (vacant || count <= 2 || share == NSNotFound) {
            if (objc_getAssociatedObject(row, &NFBInlineStackStateKey))
                NFBRemoveRowButton(row, button);
            CGRect bounds = row.bounds;
            CGRect frame = CGRectZero;
            if (vacant) {
                CGRect cell = [vacant convertRect:vacant.bounds toView:row];
                CGFloat width = MIN(44, MAX(28, CGRectGetWidth(cell)));
                frame = CGRectIntersection(bounds, CGRectMake(CGRectGetMidX(cell) - width / 2, CGRectGetMinY(bounds), width, CGRectGetHeight(bounds)));
                for (NSUInteger i = 0; i < count; i++) {
                    if (NFBInlineRectIntersects(NFBInlineRectFromCGRect(frame), occupied[i])) {
                        frame = CGRectZero;
                        break;
                    }
                }
            }
            if (CGRectGetWidth(frame) < 18 || CGRectGetHeight(frame) < 18) {
                NFBInlineRect slot;
                if (NFBCompactDownloadSlot(NFBInlineRectFromCGRect(bounds), occupied, count, rtl, &slot))
                    frame = CGRectMake(slot.x, slot.y, slot.width, slot.height);
            }
            if (CGRectGetWidth(frame) >= 18 && CGRectGetHeight(frame) >= 18) {
                button = NFBDownloadButton(row);
                button.tintColor = NFBActionColor(vacant ?: actions.lastObject ?
                                                                               : row,
                                                  actions.firstObject ?: row);
                button.accessibilityLabel = @"下载";
                if (button.superview != row) [row addSubview:button];
                button.frame = frame;
                button.hidden = NO;
                button.alpha = 1;
                [row bringSubviewToFront:button];
                objc_setAssociatedObject(row, &NFBInlineRowMediaKey, media, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                return;
            }
            if (actions.count < 2 || share == NSNotFound) {
                NFBRemoveRowButton(row, button);
                return;
            }
        }
        button = NFBDownloadButton(row);
        button.tintColor = NFBActionColor(actions[share], rtl ? actions.lastObject : actions.firstObject);
        button.accessibilityLabel = @"下载";
        if (NFBInstallInEqualStack(row, actions, actions[share], button) ||
            NFBInstallInAdjacentSlot(row, actions, share, rtl, button)) {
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

void NFBUpdateVisibleStatusInlineVideoDownload(UIView* statusView) {
    // Detail screens can own a separate toolbar outside visibleInlineActionsView.
    if ([statusView isKindOfClass:objc_getClass("T1TweetDetailsFocalStatusView")] || [statusView isKindOfClass:objc_getClass("T1ConversationFocalStatusView")])
        NFBApplyInlineActionPreferences(statusView);
    UIView* row = NFBObjectGetter(statusView, @"visibleInlineActionsView");
    if ([row isKindOfClass:UIView.class] && row != statusView && !row.hidden && row.window &&
        NFBContainingStatusView(row.superview) == statusView) {
        NFBUpdateInlineVideoDownload(row);
    } else {
        __block BOOL found = NO;
        __block UIView* anchor = nil;
        EnumerateSubviewsRecursively(statusView, ^(UIView* view) {
            if (NFBIsInlineActionsRow(view) && NFBContainingStatusView(view.superview) == statusView) {
                NFBUpdateInlineVideoDownload(view);
                if (!view.hidden && view.window) found = YES;
            } else if (!view.hidden && NFBContainingStatusView(view) == statusView &&
                       [NSStringFromClass(view.class) hasPrefix:@"TTAStatusInline"] &&
                       [NSStringFromClass(view.class) hasSuffix:@"Button"] && (!anchor || NFBIsShare(view))) {
                anchor = view;
            }
        });
        // A focal post in the replies sheet may use a separate action container.
        if (found || !anchor || !NFBIsStatusView(statusView)) return;
        for (UIView* parent = anchor.superview; parent && parent != statusView; parent = parent.superview) {
            if (parent.hidden || NFBIsInlineActionsRow(parent) || CGRectGetHeight(parent.bounds) > 64) break;
            if (CGRectGetWidth(parent.bounds) < CGRectGetWidth(statusView.bounds) * 0.5) continue;
            NSArray* actions = NFBRowActions(parent, objc_getAssociatedObject(parent, &NFBInlineDownloadButtonKey));
            if ([actions containsObject:anchor]) {
                NFBUpdateInlineVideoDownload(parent);
                break;
            }
        }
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
