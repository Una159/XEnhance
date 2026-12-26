#import "NFBVisualDebug.h"
#import <QuartzCore/QuartzCore.h>
#import "../Hooks/MediaDownloads/InlineVideoDownload.h"

@interface NFBVisualDebugSession : NSObject
@property (nonatomic, weak) UIWindow* window;
@property (nonatomic, weak) UIView* selected;
@property (nonatomic, strong) UIView* panel;
@property (nonatomic, strong) UIControl* shield;
@property (nonatomic, strong) UIView* outline;
@property (nonatomic, strong) UILabel* status;
@property (nonatomic, copy) NSDictionary* record;
@property (nonatomic, copy) dispatch_block_t rollback;
@property (nonatomic, strong) NSTimer* timer;
@property (nonatomic, copy) NSArray* beforeSave;
@property (nonatomic, copy) NSArray* afterSave;
@end

static NFBVisualDebugSession* NFBActiveSession;
static NSString* const NFBRulesKey = @"XEnhance.visualDebug.rules.v1";

static NSArray* NFBClassPath(UIView* view) {
    NSMutableArray* path = [NSMutableArray array];
    for (UIView* v = view; v && path.count < 16; v = v.superview)
        [path addObject:NSStringFromClass(v.class)];
    return [path copy];
}

@implementation NFBVisualDebugSession
- (NSArray*)rules {
    NSArray* saved = [[NSUserDefaults standardUserDefaults] arrayForKey:NFBRulesKey];
    return saved ?: @[];
}
- (void)removePreview {
    dispatch_block_t undo = self.rollback;
    self.rollback = nil;
    if (undo) undo();
}
- (void)clearSelection {
    [self removePreview];
    [self.shield removeFromSuperview];
    [self.outline removeFromSuperview];
    self.selected = nil;
    self.record = nil;
}
// Preserve a value-only snapshot after the host dismisses/reuses a
// selected view. It can still be saved/exported, never previewed again.
- (void)invalidateSelection:(NSString*)reason {
    NSMutableDictionary* evidence = [self.record mutableCopy];
    BOOL installed = self.rollback != nil;
    [self clearSelection];
    if (evidence) {
        evidence[@"selectionExpired"] = @YES;
        evidence[@"expiryReason"] = reason ?: @"宿主控件已离开";
        if (installed) {
            evidence[@"preview"] = @"已自动撤销";
            evidence[@"previewInstalled"] = @NO;
        }
        self.record = evidence;
    }
    self.status.text = reason;
}
- (void)close {
    [self clearSelection];
    [self.timer invalidate];
    self.timer = nil;
    self.beforeSave = nil;
    self.afterSave = nil;
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.panel removeFromSuperview];
    if (NFBActiveSession == self) NFBActiveSession = nil;
}
- (void)background:(NSNotification*)note {
    (void)note;
    [self close];
}
- (void)tick {
    UIWindow* window = self.window;
    if (!window || window.hidden || !self.panel.superview) {
        [self close];
        return;
    }
    UIView* target = self.selected;
    if (self.record && ![self.record[@"selectionExpired"] boolValue] &&
        (!target || target.window != window || target.hidden ||
                        ![NFBClassPath(target) isEqual:self.record[@"path"]] ||
                        !CGRectEqualToRect(target.bounds, CGRectFromString(self.record[@"bounds"])))) {
        [self invalidateSelection:@"控件已离开或复用；仍可保存诊断"];
    }
    if (self.selected) {
        for (UIView* v = self.selected; v && v != window; v = v.superview) {
            if (v.hidden || v.alpha < 0.01) {
                [self invalidateSelection:@"控件已隐藏，预览已撤销；仍可保存诊断"];
                break;
            }
        }
    }
    if (self.selected && self.rollback && !NFBVisualPreviewCurrent(self.selected)) {
        [self invalidateSelection:@"视频模型或原生权限状态已变化，预览已撤销"];
    }
    if (self.selected) {
        CGRect rect = [self.selected convertRect:self.selected.bounds toView:window];
        CGRect visible = CGRectIntersection(rect, window.bounds);
        self.outline.hidden = CGRectIsNull(visible) || CGRectIsEmpty(visible);
        if (!self.outline.hidden) self.outline.frame = visible;
        if ((self.outline.hidden || !CGRectEqualToRect(rect, CGRectFromString(self.record[@"windowFrame"]))) && self.rollback) {
            [self invalidateSelection:@"控件已不可见，预览已撤销"];
        }
    }
    if (window.subviews.lastObject != self.panel) {
        if (self.shield.superview) [window bringSubviewToFront:self.shield];
        [window bringSubviewToFront:self.panel];
    }
}
- (void)drag:(UIPanGestureRecognizer*)gesture {
    CGPoint delta = [gesture translationInView:self.window];
    [gesture setTranslation:CGPointZero inView:self.window];
    CGRect allowed = UIEdgeInsetsInsetRect(self.window.bounds, self.window.safeAreaInsets);
    CGRect f = self.panel.frame;
    f.origin.x = MAX(CGRectGetMinX(allowed), MIN(CGRectGetMaxX(allowed) - f.size.width, f.origin.x + delta.x));
    f.origin.y = MAX(CGRectGetMinY(allowed), MIN(CGRectGetMaxY(allowed) - f.size.height, f.origin.y + delta.y));
    self.panel.frame = f;
}
- (void)pick {
    [self clearSelection];
    self.shield = [[UIControl alloc] initWithFrame:self.window.bounds];
    self.shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.shield.backgroundColor = UIColor.clearColor;
    [self.shield addTarget:self action:@selector(picked:event:) forControlEvents:UIControlEventTouchUpInside];
    [self.window addSubview:self.shield];
    [self.window bringSubviewToFront:self.panel];
    self.status.text = @"返回目标页面后点选一个控件";
}
- (void)picked:(UIControl*)sender event:(UIEvent*)event {
    UITouch* touch = event.allTouches.anyObject;
    CGPoint point = [touch locationInView:self.window];
    [sender removeFromSuperview];
    self.shield = nil;
    UIView* target = touch ? [self.window hitTest:point withEvent:nil] : nil;
    if (!target || target == self.window || [target isDescendantOfView:self.panel]) {
        self.status.text = @"未命中宿主控件";
        return;
    }
    self.selected = target;
    NSString* result = NFBInspectTarget(target);
    self.record = @{@"schema": @1, @"project": @"XEnhance", @"hostVersion": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"未知", @"path": NFBClassPath(target), @"bounds": NSStringFromCGRect(target.bounds), @"windowFrame": NSStringFromCGRect([target convertRect:target.bounds toView:self.window]), @"diagnosis": result ?: @"未匹配", @"preview": @"未执行",
        @"evidence": NFBVisualDebugEvidence(target), @"selectionExpired": @NO};
    self.outline = [[UIView alloc] initWithFrame:[target convertRect:target.bounds toView:self.window]];
    self.outline.userInteractionEnabled = NO;
    self.outline.layer.borderColor = UIColor.systemOrangeColor.CGColor;
    self.outline.layer.borderWidth = 2;
    [self.window addSubview:self.outline];
    [self.window bringSubviewToFront:self.panel];
    self.status.text = [NSString stringWithFormat:@"%@\n%@", NSStringFromClass(target.class), result];
}
- (void)details {
    if (!self.record) return;
    UIViewController* presenter = self.window.rootViewController;
    while (presenter.presentedViewController)
        presenter = presenter.presentedViewController;
    NSString* body = [NSString stringWithFormat:@"%@\n位置：%@\n类路径：%@\n预览：%@",
                                                self.record[@"diagnosis"], self.record[@"windowFrame"],
                                                [self.record[@"path"] componentsJoinedByString:@" → "], self.record[@"preview"]];
    UIAlertController* alert = [UIAlertController alertControllerWithTitle:@"控件运行时诊断"
                                                                   message:body
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:alert animated:YES completion:nil];
}
- (void)preview {
    [self tick];
    UIView* target = self.selected;
    if (!target || !self.record) {
        self.status.text = @"请先点选目标";
        return;
    }
    [self removePreview];
    NSString* message = nil;
    self.rollback = NFBPreviewTarget(target, &message);
    NSMutableDictionary* record = [self.record mutableCopy];
    record[@"preview"] = message ?: @"未匹配";
    record[@"previewInstalled"] = @(self.rollback != nil);
    record[@"windowFrame"] = NSStringFromCGRect([target convertRect:target.bounds toView:self.window]);
    record[@"bounds"] = NSStringFromCGRect(target.bounds);
    self.record = record;
    self.status.text = message ?: @"没有安全的预览位置";
}
- (void)undo {
    if (self.rollback) {
        [self removePreview];
        NSMutableDictionary* record = [self.record mutableCopy];
        record[@"preview"] = @"已撤销";
        record[@"previewInstalled"] = @NO;
        self.record = record;
        self.status.text = @"已撤销本次临时预览";
    } else if (self.beforeSave && [[self rules] isEqual:self.afterSave]) {
        [[NSUserDefaults standardUserDefaults] setObject:self.beforeSave forKey:NFBRulesKey];
        self.beforeSave = nil;
        self.afterSave = nil;
        self.status.text = @"已撤销上次规则保存";
    } else {
        self.status.text = @"没有可撤销的本次操作";
    }
}
- (void)save {
    [self tick];
    if (!self.record) {
        self.status.text = @"无有效点选记录";
        return;
    }
    self.beforeSave = [self rules];
    NSMutableArray* rules = [self.beforeSave mutableCopy];
    [rules addObject:self.record];
    if (rules.count > 64) [rules removeObjectsInRange:NSMakeRange(0, rules.count - 64)];
    self.afterSave = [rules copy];
    [[NSUserDefaults standardUserDefaults] setObject:rules forKey:NFBRulesKey];
    self.status.text = [NSString stringWithFormat:@"已保存 %lu 条诊断规则（不自动执行）", (unsigned long)rules.count];
}
- (void)exportRules {
    [self tick];
    NSMutableDictionary* payload = [@{@"schema": @1, @"project": @"XEnhance", @"rules": [self rules]} mutableCopy];
    if (self.record && ![[self rules] containsObject:self.record])
        payload[@"unsavedSelection"] = self.record;
    NSData* data = [NSJSONSerialization dataWithJSONObject:payload options:NSJSONWritingPrettyPrinted error:NULL];
    if (!data) {
        self.status.text = @"规则导出失败";
        return;
    }
    NSString* json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    UIViewController* presenter = self.window.rootViewController;
    while (presenter.presentedViewController)
        presenter = presenter.presentedViewController;
    if (!presenter || !json || presenter.isBeingDismissed) {
        self.status.text = @"当前页面无法分享";
        return;
    }
    UIActivityViewController* share = [[UIActivityViewController alloc] initWithActivityItems:@[json] applicationActivities:nil];
    share.popoverPresentationController.sourceView = self.panel;
    share.popoverPresentationController.sourceRect = self.panel.bounds;
    [presenter presentViewController:share animated:YES completion:nil];
}
- (void)open:(UIWindow*)window {
    self.window = window;
    CGFloat width = MIN(340, CGRectGetWidth(window.bounds) - 16);
    self.panel = [[UIView alloc] initWithFrame:CGRectMake(8, window.safeAreaInsets.top + 8, width, 148)];
    self.panel.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.panel.layer.cornerRadius = 12;
    self.panel.layer.borderWidth = 1;
    self.panel.layer.borderColor = UIColor.separatorColor.CGColor;
    self.panel.autoresizingMask = UIViewAutoresizingFlexibleRightMargin | UIViewAutoresizingFlexibleBottomMargin;
    UILabel* heading = [UILabel new];
    heading.text = @"可视化调试 · 拖动";
    heading.font = [UIFont boldSystemFontOfSize:14];
    heading.textColor = UIColor.labelColor;
    heading.userInteractionEnabled = YES;
    [heading addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(drag:)]];
    self.status = [UILabel new];
    self.status.font = [UIFont systemFontOfSize:12];
    self.status.textColor = UIColor.secondaryLabelColor;
    self.status.numberOfLines = 3;
    self.status.userInteractionEnabled = YES;
    [self.status addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(details)]];
    self.status.text = @"先返回宿主目标页面，再点选";
    UIStackView* buttons = [UIStackView new];
    buttons.distribution = UIStackViewDistributionFillEqually;
    NSArray* titles = @[@"点选", @"预览", @"撤销", @"保存", @"导出", @"退出"];
    NSArray* actions = @[@"pick", @"preview", @"undo", @"save", @"exportRules", @"close"];
    for (NSUInteger i = 0; i < titles.count; i++) {
        UIButton* button = [UIButton buttonWithType:UIButtonTypeSystem];
        [button setTitle:titles[i] forState:UIControlStateNormal];
        button.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        [button addTarget:self action:NSSelectorFromString(actions[i]) forControlEvents:UIControlEventTouchUpInside];
        [buttons addArrangedSubview:button];
    }
    UIStackView* stack = [[UIStackView alloc] initWithArrangedSubviews:@[heading, self.status, buttons]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 4;
    stack.frame = CGRectInset(self.panel.bounds, 8, 8);
    stack.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [buttons.heightAnchor constraintEqualToConstant:44].active = YES;
    [self.panel addSubview:stack];
    [window addSubview:self.panel];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(background:)
                                                 name:UIApplicationDidEnterBackgroundNotification
                                               object:nil];
    self.timer = [NSTimer timerWithTimeInterval:0.25 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}
@end

void NFBOpenVisualDebug(UIWindow* window) {
    if (!NSThread.isMainThread || !window || window.hidden) return;
    [NFBActiveSession close];
    NFBActiveSession = [NFBVisualDebugSession new];
    [NFBActiveSession open:window];
}
