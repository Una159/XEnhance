#import "InlineVideoDownload.h"
#import <string.h>
#import <substrate.h>
#import "../HookHelpers.h"
#import "DownloadInlineButton.h"
#import "InlineDownloadLayout.h"

static char NFBInlineDownloadButtonKey;
static char NFBInlineDownloadHandlerKey;
static char NFBInlineLayoutKey;
static char NFBInlineUpdatingKey;
static char NFBMenuOwnerKey;
static char NFBMenuMediaKey;

// Bounded, in-memory diagnostics. No IDs, URLs, text, or account data.
static NSMutableDictionary<NSString*, NSNumber*>* NFBDownloadCounts;
static NSMutableDictionary<NSString*, NSString*>* NFBDownloadDetails;
static NSObject* NFBDownloadDiagnosticLock(void) {
    static NSObject* lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

static void NFBDownloadTrace(NSString* stage, id owner, NSString* detail) {
    NSString* name = owner ? NSStringFromClass(object_isClass(owner) ? owner : [owner class]) : @"-";
    NSString* key = [NSString stringWithFormat:@"%@ | %@", stage, name];
    @synchronized(NFBDownloadDiagnosticLock()) {
        if (!NFBDownloadCounts) {
            NFBDownloadCounts = [NSMutableDictionary new];
            NFBDownloadDetails = [NSMutableDictionary new];
        }
        if (!NFBDownloadCounts[key] && NFBDownloadCounts.count >= 128)
            return;
        NFBDownloadCounts[key] = @([NFBDownloadCounts[key] unsignedIntegerValue] + 1);
        if (detail.length)
            NFBDownloadDetails[key] = detail;
    }
}

NSString* NFBDownloadEntryDiagnostics(void) {
    @synchronized(NFBDownloadDiagnosticLock()) {
        NSMutableString* report = [NSMutableString stringWithFormat:@"XEnhance v7 | download entry diagnostics\nX %@ | iOS %@ | enabled=%d\n", [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"], UIDevice.currentDevice.systemVersion, [BHTSettings boolForKey:@"download_videos"]];
        for (NSString* name in @[@"TTAStatusInlineActionsView", @"T1StatusInlineActionsView", @"_TtC14T1TwitterSwift17VideoControlsView", @"_TtC14T1TwitterSwift17BottomBarControls", @"_TtC14T1TwitterSwift19ImmersiveActionView", @"_TtC14T1TwitterSwift17ImmersiveCardView"]) {
            [report appendFormat:@"class %@ = %@\n", name, NSClassFromString(name) ? @"present" : @"missing"];
        }
        for (NSString* key in [NFBDownloadCounts.allKeys sortedArrayUsingSelector:@selector(compare:)])
            [report appendFormat:@"%@ = %@ %@\n", key, NFBDownloadCounts[key], NFBDownloadDetails[key] ?: @""];
        if (!NFBDownloadCounts.count)
            [report appendString:@"No entry callbacks observed.\n"];
        return report;
    }
}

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

static NSArray* NFBResolveVideos(id model, NSUInteger depth, BOOL entry) {
    if (!model || depth > 3)
        return nil;
    if (entry && [model isKindOfClass:NSArray.class])
        return NFBVideoMedia(model);
    NSArray* single = NFBVideoMedia(@[model]);
    if (single.count)
        return single;
    NSArray* represented = NFBVideoMedia(entry ? NFBModelField(model, @"representedMediaEntities") : NFBObjectGetter(model, @"representedMediaEntities"));
    if (represented)
        return represented;
    id entities = NFBObjectGetter(model, @"entities");
    NSArray* videos = NFBVideoMedia(NFBObjectGetter(entities, @"media"));
    if (videos.count)
        return videos;
    NSArray* getters = @[@"status", @"representedStatus", @"statusViewModel", @"tweet", @"viewModel", @"mediaEntity", @"mediaInfo", @"inlineMediaInfo", @"sourceStatus", @"tweetViewModel"];
    if (entry)
        getters = [getters arrayByAddingObjectsFromArray:@[@"representedStatusViewModel", @"_viewModel", @"_status", @"mediaEntities"]];
    for (NSString* getter in getters) {
        id nested = NFBModelField(model, getter);
        if (nested && nested != model) {
            NSArray* candidate = NFBResolveVideos(nested, depth + 1, entry);
            if (candidate.count)
                return candidate;
            if (candidate)
                videos = candidate;
        }
    }
    return videos;
}

static NSArray* NFBVideosFromModel(id model, NSUInteger depth) {
    return NFBResolveVideos(model, depth, YES);
}

NSArray* NFBDownloadableMediaFromStatus(id status) {
    return NFBResolveVideos(status, 0, NO) ?: @[];
}

@interface XEnhanceVideoRowAction : UIButton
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
                     overrideButtonSize:(id)overrideSize
                                account:(id)account {
    if ([overrideSize isKindOfClass:NSValue.class] &&
        strcmp([(NSValue*)overrideSize objCType], @encode(CGSize)) == 0) {
        CGSize size = [(NSValue*)overrideSize CGSizeValue];
        if (size.width >= 8 && size.height >= 8 && size.width <= 40 && size.height <= 40)
            return size;
    }
    return CGSizeMake(19, 19);
}
- (CGSize)buttonImageSizeUsingViewModel:(id)model options:(NSUInteger)options
                     overrideButtonSize:(id)overrideSize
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
        NFBDownloadTrace(@"factory.created", self, nil);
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
        CGSize symbol = [self.class buttonImageSizeUsingViewModel:nil
                                                          options:options
                                               overrideButtonSize:size
                                                          account:account];
        self.symbolSide = MIN(symbol.width, symbol.height);
        [self xenhanceRefreshImage];
    }
    return self;
}
- (void)setViewModel:(id)viewModel {
    _viewModel = viewModel;
    NFBDownloadTrace(@"factory.bind", self, viewModel ? NSStringFromClass([viewModel class]) : @"nil");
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
    id current = NFBObjectGetter(self.delegate, @"viewModel");
    NSArray* bound = NFBVideosFromModel(self.viewModel, 0) ?: @[];
    if (!current)
        return bound;
    NSArray* live = NFBVideosFromModel(current, 0) ?: @[];
    // If both bindings exist but disagree, wait for the next host update rather
    // than downloading a previous cell's video during reuse.
    if (self.viewModel && ![live isEqualToArray:bound])
        return @[];
    return live;
}
- (void)xenhanceUpdateEnabled {
    BOOL enabled = [BHTSettings boolForKey:@"download_videos"] && [self xenhanceCurrentMedia].count > 0;
    if (self.enabled != enabled)
        self.enabled = enabled;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    NFBDownloadTrace(@"factory.window", self, self.window ? @"attached" : @"detached");
    [self xenhanceUpdateEnabled];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    [self xenhanceUpdateEnabled];
    NFBDownloadTrace(@"factory.layout", self, [NSString stringWithFormat:@"%.0fx%.0f hidden=%d enabled=%d", self.bounds.size.width, self.bounds.size.height, self.hidden, self.enabled]);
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

// Add a control class to the host's own model-driven factory, without replacing
// native buttons or modifying their layout. Unknown ABIs retain the fallback.
typedef NSArray* (*NFBActionFactoryIMP)(id, SEL, id, NSUInteger, NSUInteger, id);
static NFBActionFactoryIMP NFBOriginalActionFactory;
static NFBActionFactoryIMP NFBOriginalLegacyFactory;

static NSArray* NFBAddFactoryAction(NSArray* original, id receiver, id model) {
    NFBDownloadTrace(@"factory.hit", receiver, model ? NSStringFromClass([model class]) : @"nil");
    if (![original isKindOfClass:NSArray.class] || ![BHTSettings boolForKey:@"download_videos"] ||
        [original containsObject:XEnhanceVideoRowAction.class])
        return original;
    if (!NFBVideosFromModel(model, 0).count) {
        NFBDownloadTrace(@"factory.noMedia", receiver, model ? NSStringFromClass([model class]) : @"nil");
        return original;
    }
    NSMutableArray* names = [NSMutableArray new];
    for (id item in original) {
        if (object_isClass(item))
            [names addObject:NSStringFromClass(item)];
    }
    NSUInteger index = [original indexOfObjectPassingTest:^BOOL(id item, NSUInteger idx, BOOL* stop) {
        return object_isClass(item) && [NSStringFromClass(item).lowercaseString containsString:@"share"];
    }];
    if (index == NSNotFound) {
        NFBDownloadTrace(@"factory.noShare", receiver, [names componentsJoinedByString:@","]);
        return original;
    }
    NSMutableArray* result = [original mutableCopy];
    [result insertObject:XEnhanceVideoRowAction.class atIndex:index];
    NFBDownloadTrace(@"factory.inserted", receiver, [names componentsJoinedByString:@","]);
    return [result copy];
}

static NSArray* NFBActionFactory(id receiver, SEL selector, id model, NSUInteger options,
                                 NSUInteger displayType, id account) {
    return NFBAddFactoryAction(NFBOriginalActionFactory(receiver, selector, model, options, displayType, account), receiver, model);
}

static NSArray* NFBLegacyActionFactory(id receiver, SEL selector, id model, NSUInteger options,
                                       NSUInteger displayType, id account) {
    return NFBAddFactoryAction(NFBOriginalLegacyFactory(receiver, selector, model, options, displayType, account), receiver, model);
}

static BOOL NFBWordArgument(const char* type) {
    // NSInteger and NSUInteger have identical arm64 calling conventions.
    return strcmp(type, @encode(NSUInteger)) == 0 || strcmp(type, @encode(NSInteger)) == 0;
}

static void NFBInstallFactoryForClass(const char* name, IMP replacement, NFBActionFactoryIMP* original) {
    if (*original)
        return;
    Class host = objc_getClass(name);
    SEL selector = NSSelectorFromString(@"_t1_inlineActionViewClassesForViewModel:options:displayType:account:");
    Method method = host ? class_getClassMethod(host, selector) : NULL;
    if (!method) {
        NFBDownloadTrace(@"factory.missing", host, [NSString stringWithUTF8String:name]);
        return;
    }
    // If the legacy class inherits the already hooked implementation, it is
    // covered by the primary hook. Never wrap that IMP a second time.
    if (method_getImplementation(method) == (IMP)NFBActionFactory ||
        method_getImplementation(method) == (IMP)NFBLegacyActionFactory)
        return;
    NSMethodSignature* sig = [NSMethodSignature signatureWithObjCTypes:method_getTypeEncoding(method)];
    if (sig.numberOfArguments != 6 || sig.methodReturnType[0] != '@' ||
        [sig getArgumentTypeAtIndex:2][0] != '@' ||
        !NFBWordArgument([sig getArgumentTypeAtIndex:3]) ||
        !NFBWordArgument([sig getArgumentTypeAtIndex:4]) ||
        [sig getArgumentTypeAtIndex:5][0] != '@') {
        NFBDownloadTrace(@"factory.abiMismatch", host, [NSString stringWithUTF8String:method_getTypeEncoding(method)]);
        return;
    }
    MSHookMessageEx(object_getClass(host), selector, replacement, (IMP*)original);
    NFBDownloadTrace(*original ? @"factory.installed" : @"factory.installFailed", host,
                     [NSString stringWithUTF8String:method_getTypeEncoding(method)]);
}

static void NFBInstallFactories(void) {
    NFBInstallFactoryForClass("TTAStatusInlineActionsView", (IMP)NFBActionFactory, &NFBOriginalActionFactory);
    NFBInstallFactoryForClass("T1StatusInlineActionsView", (IMP)NFBLegacyActionFactory, &NFBOriginalLegacyFactory);
}

__attribute__((constructor)) static void NFBInstallActionFactory(void) {
    NFBInstallFactories();
    dispatch_async(dispatch_get_main_queue(), ^{
        NFBInstallFactories();
    });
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
    if (!videos.count) {
        id delegate = NFBObjectGetter(row, @"delegate");
        videos = NFBVideosFromModel(NFBObjectGetter(delegate, @"viewModel"), 0);
    }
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
            [name containsString:@"ImmersiveVideoPageView"] || [name containsString:@"ImmersiveActionView"] ||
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
                if (visiblePages == 1) {
                    NSArray* pageMedia = NFBVideosFromModel(page, 0);
                    NFBDownloadTrace(@"player.pageModel", page, [NSString stringWithFormat:@"media=%lu", (unsigned long)pageMedia.count]);
                    return pageMedia ?: @[];
                }
                NFBDownloadTrace(@"player.pageAmbiguous", view, [NSString stringWithFormat:@"pages=%lu", (unsigned long)visiblePages]);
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

static UIView* NFBPlayerPolicyScope(UIView* controls) {
    UIView* policyScope = controls;
    for (UIView* parent = controls.superview; parent; parent = parent.superview) {
        NSString* name = NSStringFromClass(parent.class);
        if ([name containsString:@"BottomBarControls"] || [name containsString:@"ImmersiveCardView"]) {
            policyScope = parent;
            if ([name containsString:@"ImmersiveCardView"])
                break;
        }
    }
    return policyScope;
}

static BOOL NFBPlayerHasNativeDownload(UIView* scope) {
    __block BOOL present = NO;
    EnumerateSubviewsRecursively(scope, ^(UIView* view) {
        if (NFBIsNativeDownload(view))
            present = YES;
    });
    return present;
}

static BOOL NFBStartDownload(UIView* owner, BOOL fullscreen) {
    if (![BHTSettings boolForKey:@"download_videos"] || !owner.window)
        return NO;
    NSArray* media = NFBMediaForOwner(owner, fullscreen);
    if (!media.count) {
        NFBDownloadTrace(fullscreen ? @"player.tapNoMedia" : @"row.tapNoMedia", owner, nil);
        return NO;
    }
    NFBDownloadTrace(fullscreen ? @"player.tap" : @"row.tap", owner, nil);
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
                    if (!current)
                        return;
                    if (fullscreen && NFBPlayerHasNativeDownload(NFBPlayerPolicyScope(current))) {
                        NFBDownloadTrace(@"player.tapNativePreserved", current, nil);
                        return;
                    }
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
        if (view == row || [view isKindOfClass:XEnhanceVideoRowAction.class] || [view.accessibilityIdentifier hasPrefix:@"XEnhance."] || view == plugin || (plugin && [view isDescendantOfView:plugin]) ||
            !NFBIsVisibleInRow(view, row) || !NFBIsHostAction(view))
            return;
        for (UIView* parent = view.superview; parent && parent != row; parent = parent.superview) {
            if (parent == plugin || [parent.accessibilityIdentifier hasPrefix:@"XEnhance."] || [parent isKindOfClass:XEnhanceVideoRowAction.class] || NFBIsHostAction(parent) || NFBIsInlineActionsRow(parent))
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

// Only manual-layout, direct sibling controls can be repositioned without
// breaking constraints or truncating native hit areas. All changes are reversible.
static BOOL NFBExpandManualRow(UIView* row, NSArray<UIView*>* actions, NSUInteger insertion, UIButton* button) {
    NFBInlineRect native[12], plan[13];
    if (actions.count < 2 || actions.count > 12)
        return NO;
    for (NSUInteger i = 0; i < actions.count; i++) {
        UIView* action = actions[i];
        if (action.superview != row || !action.translatesAutoresizingMaskIntoConstraints ||
            !CGAffineTransformIsIdentity(action.transform))
            return NO;
        native[i] = NFBInlineRectFromCGRect(action.frame);
    }
    if (!NFBPlanExpandedActions(NFBInlineRectFromCGRect(row.bounds), native, actions.count, insertion, plan))
        return NO;
    for (NSUInteger i = 0; i < actions.count; i++) {
        NFBInlineRect target = plan[i < insertion ? i : i + 1];
        if (target.width + 0.01 < native[i].width)
            return NO;
    }
    NSMutableArray* placements = [NSMutableArray new];
    for (NSUInteger i = 0; i < actions.count; i++) {
        UIView* action = actions[i];
        NFBInlineRect target = plan[i < insertion ? i : i + 1];
        NFBActionPlacement* placement = [NFBActionPlacement new];
        placement.view = action;
        placement.originalCenter = action.center;
        placement.originalTransform = action.transform;
        placement.appliedCenter = CGPointMake(target.x + target.width / 2, target.y + target.height / 2);
        placement.appliedTransform = action.transform;
        action.center = placement.appliedCenter;
        [placements addObject:placement];
    }
    objc_setAssociatedObject(row, &NFBInlineLayoutKey, placements, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NFBInlineRect slot = plan[insertion];
    if (button.superview != row)
        [row addSubview:button];
    button.frame = CGRectMake(slot.x, slot.y, slot.width, slot.height);
    button.hidden = NO;
    [row bringSubviewToFront:button];
    return YES;
}

void NFBUpdateInlineVideoDownload(UIView* row) {
    if (![NSThread isMainThread] || objc_getAssociatedObject(row, &NFBInlineUpdatingKey))
        return;
    objc_setAssociatedObject(row, &NFBInlineUpdatingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    @try {
        NFBRestoreInlineVideoDownload(row);
        UIButton* button = objc_getAssociatedObject(row, &NFBInlineDownloadButtonKey);
        NFBDownloadTrace(@"row.hit", row, [NSString stringWithFormat:@"%.0fx%.0f", row.bounds.size.width, row.bounds.size.height]);
        if (![BHTSettings boolForKey:@"download_videos"] || !row.window || row.hidden || CGRectIsEmpty(row.bounds)) {
            NFBDownloadTrace(@"row.inactive", row, nil);
            [button removeFromSuperview];
            return;
        }
        if (!NFBInlineVideos(row).count) {
            NFBDownloadTrace(@"row.noMedia", row, nil);
            [button removeFromSuperview];
            return;
        }
        __block BOOL factoryOwnsRow = NO;
        EnumerateSubviewsRecursively(row, ^(UIView* view) {
            if ([view isKindOfClass:XEnhanceVideoRowAction.class] && ((UIButton*)view).enabled && NFBIsVisibleInRow(view, row))
                factoryOwnsRow = YES;
        });
        if (factoryOwnsRow) {
            NFBDownloadTrace(@"row.factoryVisible", row, nil);
            [button removeFromSuperview];
            return;
        }
        NSArray<UIView*>* actions = NFBRowActions(row, button);
        if (actions.count < 2 || actions.count > 12) {
            NFBDownloadTrace(@"row.actionCount", row, [NSString stringWithFormat:@"%lu", (unsigned long)actions.count]);
            [button removeFromSuperview];
            return;
        }
        BOOL rtl = row.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        NSUInteger share = [actions indexOfObjectPassingTest:^BOOL(UIView* view, NSUInteger idx, BOOL* stop) {
            return NFBIsShare(view);
        }];
        if (share == NSNotFound) {
            NSMutableArray* names = [NSMutableArray new];
            for (UIView* action in actions)
                [names addObject:NSStringFromClass(action.class)];
            NFBDownloadTrace(@"row.noShare", row, [names componentsJoinedByString:@","]);
            [button removeFromSuperview];
            return;
        }
        button = NFBDownloadButton(row, NO);
        button.tintColor = actions[share].tintColor ?: UIColor.secondaryLabelColor;
        if (NFBInstallInEqualStack(row, actions, actions[share], button)) {
            NFBDownloadTrace(@"row.stackPlaced", row, nil);
            return;
        }
        if ([button.superview isKindOfClass:UIStackView.class])
            [button removeFromSuperview];
        CGRect slot = CGRectZero;
        {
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
                if (NFBExpandManualRow(row, actions, rtl ? share + 1 : share, button)) {
                    NFBDownloadTrace(@"row.expanded", row, NSStringFromCGRect(button.frame));
                    return;
                }
                NFBDownloadTrace(@"row.noSlot", row, [NSString stringWithFormat:@"gap=%.0f actions=%lu", gap, (unsigned long)actions.count]);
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
        NFBDownloadTrace(@"row.placed", row, NSStringFromCGRect(button.frame));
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
    // Unknown controls may be playback speed, captions, or settings. Only
    // a recognized More button is an eligible primary-menu owner.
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
        if (!insideBottomBar && [NSStringFromClass(controls.class) containsString:@"VideoControlsView"])
            NFBUpdatePrimaryMenus(controls, YES);
        UIButton* button = objc_getAssociatedObject(controls, &NFBInlineDownloadButtonKey);
        NFBDownloadTrace(@"player.hit", controls, [NSString stringWithFormat:@"%.0fx%.0f", controls.bounds.size.width, controls.bounds.size.height]);
        if (!controls.window || ![BHTSettings boolForKey:@"download_videos"] || controls.hidden || controls.alpha <= 0.01) {
            NFBDownloadTrace(@"player.inactive", controls, nil);
            [button removeFromSuperview];
            return;
        }
        if (!NFBFullscreenVideos(controls).count) {
            NFBDownloadTrace(@"player.noMedia", controls, nil);
            [button removeFromSuperview];
            return;
        }
        UIView* policyScope = NFBPlayerPolicyScope(controls);
        BOOL nativePresent = NFBPlayerHasNativeDownload(policyScope);
        if (nativePresent) {
            // Preserve native visibility and enabled state, including access checks.
            NFBDownloadTrace(@"player.nativePreserved", controls, nil);
            [button removeFromSuperview];
            return;
        }
        __block BOOL otherPlaced = NO;
        EnumerateSubviewsRecursively(policyScope, ^(UIView* view) {
            if (view == button || ![view.accessibilityIdentifier isEqualToString:@"XEnhance.FullscreenVideoDownload"] || !NFBIsVisibleInRow(view, policyScope))
                return;
            // An inner toolbar may supersede an outer fallback, never vice versa.
            if (![controls isDescendantOfView:view.superview])
                otherPlaced = YES;
        });
        if (otherPlaced) {
            NFBDownloadTrace(@"player.otherPlaced", controls, nil);
            [button removeFromSuperview];
            return;
        }
        // Prefer a separate control inside the player's actual toolbar, without
        // overlaying a scrubber or replacing an existing native download action.
        NSArray<UIView*>* actions = NFBRowActions(controls, button);
        if (actions.count < 1 || actions.count > 64 || controls.bounds.size.height > 90) {
            NFBDownloadTrace(@"player.unsuitableBar", controls, [NSString stringWithFormat:@"actions=%lu height=%.0f", (unsigned long)actions.count, controls.bounds.size.height]);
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
            NFBDownloadTrace(@"player.noSlot", controls, [NSString stringWithFormat:@"actions=%lu", (unsigned long)actions.count]);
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
        for (UIView* parent = controls.superview; parent; parent = parent.superview) {
            if ([NSStringFromClass(parent.class) containsString:@"BottomBarControls"]) {
                UIButton* previous = objc_getAssociatedObject(parent, &NFBInlineDownloadButtonKey);
                [previous removeFromSuperview];
                break;
            }
        }
        NFBDownloadTrace(@"player.placed", controls, NSStringFromCGRect(button.frame));
    } @finally {
        objc_setAssociatedObject(controls, &NFBInlineUpdatingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

void NFBUpdateFullscreenPrimaryMenu(UIView* bottomBar) {
    if (![NSThread isMainThread])
        return;
    NFBUpdatePrimaryMenus(bottomBar, YES);
    __block BOOL innerPlaced = NO;
    EnumerateSubviewsRecursively(bottomBar, ^(UIView* view) {
        if (view != bottomBar && [NSStringFromClass(view.class) containsString:@"VideoControlsView"]) {
            NFBUpdateFullscreenVideoDownload(view);
            UIButton* childButton = objc_getAssociatedObject(view, &NFBInlineDownloadButtonKey);
            if (childButton.superview && NFBIsVisibleInRow(childButton, bottomBar))
                innerPlaced = YES;
        }
    });
    if (innerPlaced) {
        UIButton* outer = objc_getAssociatedObject(bottomBar, &NFBInlineDownloadButtonKey);
        [outer removeFromSuperview];
    } else {
        NFBUpdateFullscreenVideoDownload(bottomBar);
    }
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
