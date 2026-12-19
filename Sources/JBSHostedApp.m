#import "JBS.h"
#import "JBSFavorites.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <signal.h>
#include <string.h>
#include <dlfcn.h>

// 0.2.0：不再"借"目标 App 自己的 windowScene。
// iPhone 上一次只有一个前台 App，后台 App 的 scene 会被系统断开，所以
// app.mainScene.hostManager 这条路在 iOS 15–17 上必然拿不到可用视图。
// 现在按 FrontBoard 公开给系统进程的接线方式，自己为目标 App 造一个 scene，
// 再把它的 presentationView 放进我们的面板里（同 FrontBoardAppLauncher /
// LiveContainer MultitaskSupport 的做法）。
//
// 关键调用链（全部走 objc_msgSend + 运行时校验，避免依赖私有头文件）：
//   UIApplication -launchApplicationWithIdentifier:suspended:
//   RBSProcessIdentity identityForEmbeddedApplicationIdentifier:
//   RBSProcessHandle handleForPredicate:error: → auditToken / identity / pid
//   FBProcessManager -registerProcessForAuditToken:
//   FBSMutableSceneDefinition + FBSSceneIdentity + FBSSceneClientIdentity
//     + UIApplicationSceneSpecification + FBSMutableSceneParameters
//   FBSceneManager -createSceneWithDefinition:initialParameters:
//   scene.uiPresentationManager -createPresenterWithIdentifier: → activate
//   presenter.presentationView

static NSString *const kErrorDomain = @"com.jiboteng.split.experimental";

static NSError *JBSError(NSString *text) {
    return [NSError errorWithDomain:kErrorDomain code:1
                           userInfo:@{NSLocalizedDescriptionKey:text}];
}

// 只接受返回值/参数完全匹配的私有方法，避免把签名不符的 SEL 发出去。
static BOOL JBSSig(id object, NSString *name, const char *ret, NSArray<NSString *> *args) {
    SEL sel = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:sel]) return NO;
    NSMethodSignature *sig = [object methodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != args.count + 2) return NO;
    if (ret && strcmp(sig.methodReturnType, ret) != 0) return NO;
    for (NSUInteger i = 0; i < args.count; i++) {
        const char *want = args[i].UTF8String;
        const char *have = [sig getArgumentTypeAtIndex:i + 2];
        if (want[0] == '@') { if (have[0] != '@') return NO; }
        else if (strcmp(want, have) != 0) return NO;
    }
    return YES;
}

static id JBSObj(id object, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    if (!JBSSig(object, name, "@", @[])) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, sel);
}

static id JBSClassObj(id cls, NSString *name, id arg) {
    SEL sel = NSSelectorFromString(name);
    if (!JBSSig(cls, name, "@", @[@"@"])) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(cls, sel, arg);
}

// 结构体返回值（auditToken）只能借 NSInvocation 取，不能假设布局。
static NSData *JBSStructReturn(id object, NSString *name) {
    SEL sel = NSSelectorFromString(name);
    if (![object respondsToSelector:sel]) return nil;
    NSMethodSignature *sig = [object methodSignatureForSelector:sel];
    if (!sig || sig.methodReturnLength == 0) return nil;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = object;
    inv.selector = sel;
    [inv invoke];
    void *buffer = calloc(1, sig.methodReturnLength);
    [inv getReturnValue:buffer];
    NSData *data = [NSData dataWithBytes:buffer length:sig.methodReturnLength];
    free(buffer);
    return data;
}

// 结构体按值传参（auditToken）同理。
static BOOL JBSCallWithStruct(id object, NSString *name, NSData *value) {
    SEL sel = NSSelectorFromString(name);
    if (![object respondsToSelector:sel]) return NO;
    NSMethodSignature *sig = [object methodSignatureForSelector:sel];
    if (!sig || sig.numberOfArguments != 3) return NO;
    NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
    inv.target = object;
    inv.selector = sel;
    void *buffer = calloc(1, MAX(value.length, (NSUInteger)8));
    [value getBytes:buffer length:value.length];
    [inv setArgument:buffer atIndex:2];
    [inv invoke];
    free(buffer);
    return YES;
}

@interface JBSHostedApp () {
    JBSCleanupState _cleanup;
}
@property(nonatomic, readwrite) NSString *bundleID;
@property(nonatomic, readwrite) UIView *view;
@property(nonatomic, readwrite) JBSHostFailure failureKind;
@property(nonatomic) NSString *sceneID;
@property(nonatomic) id scene;
@property(nonatomic) id presenter;
@property(nonatomic) NSInteger pid;
@property(nonatomic) BOOL launchedByUs;
@property(nonatomic) id processHandle;
@property(nonatomic) id processIdentity;
@property(nonatomic) CGRect paneFrame;
// 跨进程推 scene 设置的记账：次数、上一次的帧、上次时间。
@property(nonatomic) NSInteger settingsPushCount;
@property(nonatomic) CGRect lastPushFrame;
@property(nonatomic) NSTimeInterval lastPushTime;
// 这个 scene 已经销毁过，别再对同一个 ID 发第二次 destroy。
@property(nonatomic) BOOL sceneDestroyed;
// 借用系统窗口模式用到的状态。
@end

// 这个 pid 现在归哪个应用管：问 SpringBoard 自己的进程表（FBProcessManager）。
// 不引 libproc（iOS SDK 里没有公开头文件），也不靠路径猜。
static NSString *JBSBundleIDForPID(pid_t pid) {
    if (pid <= 0) return nil;
    Class mgrCls = NSClassFromString(@"FBProcessManager");
    id mgr = nil;
    if (mgrCls && [mgrCls respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        @try {
            mgr = ((id (*)(id, SEL))objc_msgSend)((id)mgrCls, NSSelectorFromString(@"sharedInstance"));
        } @catch (id ignored) {}
    }
    id process = nil;
    SEL byPid = NSSelectorFromString(@"processForPID:");
    if (mgr && [mgr respondsToSelector:byPid]) {
        @try {
            process = ((id (*)(id, SEL, int))objc_msgSend)(mgr, byPid, (int)pid);
        } @catch (id ignored) {}
    }
    if (!process) return nil;
    NSString *bid = nil;
    @try {
        id identity = [process valueForKey:@"identity"];
        bid = [identity valueForKey:@"bundleIdentifier"];
    } @catch (id ignored) {}
    if (!bid.length) {
        @try { bid = [process valueForKey:@"bundleIdentifier"]; } @catch (id ignored) {}
    }
    return [bid isKindOfClass:NSString.class] ? bid : nil;
}

BOOL JBSProcessBelongsToBundle(pid_t pid, NSString *bundleID) {
    if (pid <= 0 || !bundleID.length) return NO;
    if (pid == getpid()) return NO;                  // 绝不碰自己（SpringBoard）
    NSString *owner = JBSBundleIDForPID(pid);
    if (!owner.length) return NO;                    // 查不到归属就不动手
    return [owner isEqualToString:bundleID];
}

@implementation JBSHostedApp

+ (NSString *)unavailableReason {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion < 15 || v.majorVersion > 17 ||
        (v.majorVersion == 17 && (v.minorVersion > 3 || (v.minorVersion == 3 && v.patchVersion > 1))))
        return @"本工程的目标范围为 iOS 15.0–17.3.1，当前系统不在范围内。";
    for (NSString *name in @[@"FBSceneManager", @"FBSMutableSceneDefinition", @"FBSSceneIdentity",
                             @"FBSSceneClientIdentity", @"UIApplicationSceneSpecification",
                             @"FBSMutableSceneParameters", @"UIMutableApplicationSceneSettings",
                             @"RBSProcessIdentity", @"RBSProcessPredicate", @"RBSProcessHandle",
                             @"FBProcessManager"]) {
        if (!NSClassFromString(name)) return [NSString stringWithFormat:@"此系统缺少 %@，不能承载第二个应用。", name];
    }
    if (!JBSSig(NSClassFromString(@"FBSceneManager"), @"sharedInstance", "@", @[]))
        return @"FBSceneManager 接口不可用。";
    return nil;
}

- (instancetype)initWithBundleID:(NSString *)bundleID {
    if ((self = [super init])) {
        _bundleID = [bundleID copy];
        _pid = -1;
        _sceneLevel = 1;
    }
    return self;
}

// 等待 RunningBoard 认到这个进程；期间让主线程继续转。
- (id)waitForHandle:(id)predicate timeout:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    do {
        NSError *error = nil;
        id handle = nil;
        Class handleClass = NSClassFromString(@"RBSProcessHandle");
        SEL sel = NSSelectorFromString(@"handleForPredicate:error:");
        if ([(id)handleClass respondsToSelector:sel]) {
            NSMethodSignature *sig = [handleClass methodSignatureForSelector:sel];
            NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
            inv.target = (id)handleClass;
            inv.selector = sel;
            [inv setArgument:&predicate atIndex:2];
            [inv setArgument:&error atIndex:3];
            [inv invoke];
            [inv getReturnValue:&handle];
        }
        if (handle) return handle;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    } while ([deadline timeIntervalSinceNow] > 0);
    return nil;
}

- (void)notePushDone:(CGRect)frame {
    self.settingsPushCount += 1;
    self.lastPushFrame = frame;
    self.lastPushTime = CACurrentMediaTime();
}

- (BOOL)applyFrame:(CGRect)frame {
    id scene = self.scene;
    if (!scene) return NO;
    // 跨进程改 scene 设置是有代价的：推得太勤（键盘轮询、反复重排）系统会判定非法操作，
    // 直接把 SpringBoard 带走。这里做三道闸：帧没变不推、12 次/秒封顶、单 scene 累计 240 次。
    if (self.settingsPushCount >= 240) return NO;
    CGRect rounded = CGRectMake(round(frame.origin.x), round(frame.origin.y),
                                round(frame.size.width), round(frame.size.height));
    if (self.settingsPushCount > 0 && CGRectEqualToRect(rounded, self.lastPushFrame)) return YES;
    NSTimeInterval now = CACurrentMediaTime();
    if (self.settingsPushCount > 0 && now - self.lastPushTime < 0.08) return NO;
    id current = JBSObj(scene, @"settings");
    if (!current) return NO;
    id settings = [current respondsToSelector:@selector(mutableCopy)] ? [current mutableCopy] : nil;
    if (!settings) return NO;
    @try {
        [settings setValue:[NSValue valueWithCGRect:frame] forKey:@"frame"];
        [settings setValue:@(YES) forKey:@"foreground"];
        [settings setValue:@(0) forKey:@"statusBarDisabled"];
        if ([settings respondsToSelector:NSSelectorFromString(@"setFrame:")])
            ((void (*)(id, SEL, CGRect))objc_msgSend)(settings, NSSelectorFromString(@"setFrame:"), frame);
    } @catch (id failure) {
        return NO;
    }
    SEL withBlock = NSSelectorFromString(@"updateSettingsWithBlock:");
    if ([scene respondsToSelector:withBlock]) {
        CGRect target = frame;
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(scene, withBlock, ^(id mutable) {
                @try {
                    [mutable setValue:[NSValue valueWithCGRect:target] forKey:@"frame"];
                    [mutable setValue:@(YES) forKey:@"foreground"];
                    [mutable setValue:@(0) forKey:@"statusBarDisabled"];
                } @catch (id ignored) {}
            });
            [self notePushDone:rounded];
            return YES;
        } @catch (id ignored) {}
    }
    SEL three = NSSelectorFromString(@"updateSettings:withTransitionContext:completion:");
    SEL two = NSSelectorFromString(@"updateSettings:withTransitionContext:");
    if ([scene respondsToSelector:three]) {
        @try {
            ((void (*)(id, SEL, id, id, id))objc_msgSend)(scene, three, settings, nil, nil);
            [self notePushDone:rounded];
            return YES;
        } @catch (id ignored) { return NO; }
    }
    if ([scene respondsToSelector:two]) {
        @try {
            ((void (*)(id, SEL, id, id))objc_msgSend)(scene, two, settings, nil);
            [self notePushDone:rounded];
            return YES;
        } @catch (id ignored) { return NO; }
    }
    return NO;
}

// scene 是否已经真的出画面（contentState==2）。没就绪时上层可以再推一把。
- (BOOL)sceneIsReady {
    if (self.borrowed) return self.view != nil;
    id scene = self.scene;
    if (!scene) return NO;
    @try {
        if ([scene respondsToSelector:NSSelectorFromString(@"contentState")])
            return ((NSInteger (*)(id, SEL))objc_msgSend)(scene, NSSelectorFromString(@"contentState")) == 2;
    } @catch (id ignored) {}
    return NO;
}

// presentationView 里有没有内容层：0 = App 根本没接上这个 scene；>0 = 接上了但可能没合成。
- (NSInteger)contentLayerCount {
    UIView *presentation = JBSObj(self.presenter, @"presentationView");
    return (NSInteger)presentation.layer.sublayers.count;
}

/* 有些 App 不跟随窗口尺寸（直接用 UIScreen 排版），塞进面板就只露出上半截。
 * 打开这个开关后统一按整屏尺寸渲染，再把整幅画面等比缩进面板：画面完整，代价是字小一点。
 * 默认开启；关掉则尽量让 App 按面板真实尺寸重排（适配的 App 更清晰）。 */
- (BOOL)renderFullScreen {
    id value = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("FullScreenRender"), CFSTR("com.jiboteng.split"));
    return value ? [value boolValue] : YES;
}

- (CGRect)renderFrameForPane:(CGRect)pane {
    if (![self renderFullScreen]) return pane;
    CGRect screen = UIScreen.mainScreen.bounds;
    if (screen.size.width < 100 || screen.size.height < 100) return pane;
    // 分屏面板本来就接近整屏宽度：交给 App 按面板尺寸重排，画面才铺满、不出黑边。
    if (pane.size.width >= screen.size.width - 1) return pane;
    return CGRectMake(0, 0, screen.size.width, screen.size.height);
}

// scene 的实际尺寸（系统可能不理我们的 frame）。
- (CGSize)sceneSize {
    id settings = JBSObj(self.scene, @"settings");
    id value = [settings respondsToSelector:@selector(valueForKey:)] ? [settings valueForKey:@"frame"] : nil;
    return [value isKindOfClass:NSValue.class] ? [value CGRectValue].size : CGSizeZero;
}

/* 如果系统把 scene 固定在整屏尺寸，App 就永远按整屏排版——窗口里只能看到一部分。
 * 这时把呈现视图等比缩放到窗口大小，至少能看全；能拿到小尺寸时则原样铺满。 */
- (void)fitPresentationView {
    UIView *presentation = JBSObj(self.presenter, @"presentationView");
    if (![presentation isKindOfClass:UIView.class]) return;
    CGSize box = self.view.bounds.size;
    CGSize scene = [self sceneSize];
    if (box.width < 40 || box.height < 40 || scene.width < 40 || scene.height < 40) return;
    BOOL matches = fabs(scene.width - box.width) < 2 && fabs(scene.height - box.height) < 2;
    presentation.transform = CGAffineTransformIdentity;
    if (matches) {
        presentation.frame = self.view.bounds;
        return;
    }
    // 面板宽度已经等于屏宽，但 App 仍按整屏高度排版时：按宽度铺满，
    // 上下多出来的部分裁掉。以前这里等比缩小，结果左右露出两条大黑边。
    BOOL widthFirst = (scene.width >= box.width - 2) && (scene.height > box.height + 2);
    CGFloat scale = widthFirst ? (box.width / scene.width)
                               : MIN(box.width / scene.width, box.height / scene.height);
    presentation.bounds = CGRectMake(0, 0, scene.width, scene.height);
    presentation.transform = CGAffineTransformMakeScale(scale, scale);
    presentation.center = widthFirst
        ? CGPointMake(box.width / 2, scene.height * scale / 2)
        : CGPointMake(box.width / 2, box.height / 2);
}

// 空的面板把呈现器重新挂一次，很多"scene 就绪但没内容"的情况这一步能救回来。
- (void)reattachIfEmpty {
    if (!self.presenter) return;
    if ([self contentLayerCount] > 0) return;
    SEL deactivate = NSSelectorFromString(@"deactivate");
    SEL activate = NSSelectorFromString(@"activate");
    @try {
        if ([self.presenter respondsToSelector:deactivate])
            ((void (*)(id, SEL))objc_msgSend)(self.presenter, deactivate);
        if ([self.presenter respondsToSelector:activate])
            ((void (*)(id, SEL))objc_msgSend)(self.presenter, activate);
    } @catch (id ignored) {}
}

- (void)reassertForeground {
    if (!self.scene) return;
    [self applyFrame:[self renderFrameForPane:(self.paneFrame.size.width > 1 ? self.paneFrame : self.view.bounds)]];
}

- (void)setPaneFrame:(CGRect)frame {
    [self willChangeValueForKey:@"paneFrame"];
    _paneFrame = frame;
    [self didChangeValueForKey:@"paneFrame"];
    self.view.frame = frame;
    if (self.borrowed) return;   // 卡片用自动布局，别去改子视图 frame
    self.view.subviews.firstObject.frame = self.view.bounds;
    [self applyFrame:[self renderFrameForPane:frame]];
    [self fitPresentationView];
}

/* ==================== 暂停卡片模式 ====================
 * 微信（com.tencent.xin）、美团众包这类 App 用 UIScene 生命周期，只认系统发给它的那个 scene：
 *   · 我们自造私有 FBScene —— 它判定非法，要么自杀，要么把桌面一起带崩；
 *   · 把它系统的窗口视图搬进我们的容器 —— 渲染 surface 绑在原窗口上，搬走就是黑屏，
 *     而且每帧重挂会让桌面布局抖动到卡死（0.2.2 实测如此）。
 * 所以在分屏里它们只做"占位卡片"：点一下就切到它的全屏，回来一点胶囊就回分屏布局。
 */

- (void)buildPausedCardWithCompletion:(void (^)(NSError *))completion {
    CGRect pane = self.paneFrame.size.width > 1 ? self.paneFrame
                                                : CGRectMake(0, 0, UIScreen.mainScreen.bounds.size.width,
                                                             UIScreen.mainScreen.bounds.size.height * 0.5);
    UIView *card = [[UIView alloc] initWithFrame:pane];
    card.clipsToBounds = YES;
    card.backgroundColor = [UIColor colorWithWhite:0.07 alpha:1];
    card.layer.cornerRadius = 18;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.userInteractionEnabled = YES;

    UIImage *appIcon = JBSAppIconImage(self.bundleID);

    // 用应用图标放大做一层虚化底：卡片看起来是"暂停中的这个应用"，不是一块坏掉的黑屏。
    if (appIcon) {
        UIImageView *backdrop = [[UIImageView alloc] initWithImage:appIcon];
        backdrop.contentMode = UIViewContentModeScaleAspectFill;
        backdrop.frame = card.bounds;
        backdrop.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        backdrop.alpha = 0.55;
        [card addSubview:backdrop];
        UIVisualEffectView *blur = [[UIVisualEffectView alloc]
            initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleDark]];
        blur.frame = card.bounds;
        blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        blur.userInteractionEnabled = NO;
        [card addSubview:blur];
    }

    UIImageView *iconView = [[UIImageView alloc] initWithImage:appIcon];
    iconView.contentMode = UIViewContentModeScaleAspectFit;
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:iconView];

    UILabel *name = [UILabel new];
    name.text = JBSAppDisplayName(self.bundleID);
    name.textColor = UIColor.whiteColor;
    name.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    name.textAlignment = NSTextAlignmentCenter;
    name.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:name];

    UILabel *hint = [UILabel new];
    hint.text = @"点一下切到它的全屏；回到分屏点屏幕右边的小胶囊";
    hint.textColor = [UIColor colorWithWhite:1 alpha:0.55];
    hint.font = [UIFont systemFontOfSize:11.5];
    hint.textAlignment = NSTextAlignmentCenter;
    hint.numberOfLines = 2;
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:hint];

    UIView *badge = [UIView new];
    badge.backgroundColor = [UIColor colorWithWhite:1 alpha:0.10];
    badge.layer.cornerRadius = 11;
    badge.translatesAutoresizingMaskIntoConstraints = NO;
    [card addSubview:badge];
    UILabel *badgeText = [UILabel new];
    badgeText.text = @"切换模式";
    badgeText.textColor = [UIColor colorWithWhite:1 alpha:0.75];
    badgeText.font = [UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    badgeText.translatesAutoresizingMaskIntoConstraints = NO;
    [badge addSubview:badgeText];

    CGFloat side = MIN(pane.size.width * 0.24, 76);
    [NSLayoutConstraint activateConstraints:@[
        [iconView.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [iconView.centerYAnchor constraintEqualToAnchor:card.centerYAnchor constant:-34],
        [iconView.widthAnchor constraintEqualToConstant:side],
        [iconView.heightAnchor constraintEqualToConstant:side],
        [name.topAnchor constraintEqualToAnchor:iconView.bottomAnchor constant:12],
        [name.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [hint.topAnchor constraintEqualToAnchor:name.bottomAnchor constant:8],
        [hint.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [hint.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [badge.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [badge.centerXAnchor constraintEqualToAnchor:card.centerXAnchor],
        [badgeText.leadingAnchor constraintEqualToAnchor:badge.leadingAnchor constant:9],
        [badgeText.trailingAnchor constraintEqualToAnchor:badge.trailingAnchor constant:-9],
        [badgeText.topAnchor constraintEqualToAnchor:badge.topAnchor constant:4],
        [badgeText.bottomAnchor constraintEqualToAnchor:badge.bottomAnchor constant:-4],
    ]];

    [card addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                      action:@selector(pausedCardTapped)]];
    self.view = card;
    _cleanup.enabledHost = YES;
    JBSTrace([NSString stringWithFormat:@"%@ 作为暂停卡片占位", self.bundleID]);
    completion(nil);
}

- (void)pausedCardTapped {
    if (self.onResumeTap) self.onResumeTap();
}

/* 早期版本按包名拦过微信；现在不按包名拦任何应用：能不能托管由实测结果决定。 */

// 进程只拉一次：第一次点击就把它叫醒，后面建 scene、重开会话都能直接复用。
- (NSString *)ensureProcessReady {
    if (self.processHandle && self.pid > 0) return nil;
    id identity = JBSClassObj(NSClassFromString(@"RBSProcessIdentity"),
                              @"identityForEmbeddedApplicationIdentifier:", self.bundleID);
    if (!identity) return @"无法为这个 Bundle ID 生成进程身份。";
    id predicate = JBSClassObj(NSClassFromString(@"RBSProcessPredicate"), @"predicateMatchingIdentity:", identity);
    if (!predicate) return @"无法生成进程查询条件。";

    id handle = [self waitForHandle:predicate timeout:0.12];
    id killPref = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("KillBeforeLaunch"),
                                                                 CFSTR("com.jiboteng.split"));
    if (handle && [killPref boolValue]) {
        pid_t old = ((pid_t (*)(id, SEL))objc_msgSend)(handle, NSSelectorFromString(@"pid"));
        if (old > 0) {
            JBSTrace([NSString stringWithFormat:@"结束 %@ 的旧进程 %d", self.bundleID, (int)old]);
            kill(old, SIGKILL);
            for (int i = 0; i < 30 && [self waitForHandle:predicate timeout:0.05]; i++) {}
        }
        handle = nil;
    }
    if (!handle) {
        // 关键：不能 suspended 启动。挂起的进程不会为 scene 出画面（面板永远黑屏），
        // 必须按 FrontBoard 的方式先把进程真正拉起来，再登记、建 scene。
        JBSTrace([NSString stringWithFormat:@"拉起 %@", self.bundleID]);
        self.launchedByUs = YES;
        if (![self spawnProcessWithIdentity:identity]) {
            id app = UIApplication.sharedApplication;
            SEL launch = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
            if ([app respondsToSelector:launch])
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(app, launch, self.bundleID, NO);
        }
        // 最多等 0.45 秒，拿不到也放行：scene 的 clientIdentity 用 identity 就够，
        // 应用进程起来后 FrontBoard 会自己把 workspace 接上来。
        // 以前这里死等 6 秒，冷启动慢的应用（高德地图这类）会把 SpringBoard 主线程
        // 长时间占住，叠加启动事务直接吃看门狗超时 —— 表现就是"一开就注销"。
        handle = [self waitForHandle:predicate timeout:0.45];
    }
    self.processIdentity = identity;
    if (handle) {
        self.processHandle = handle;
        self.pid = ((int (*)(id, SEL))objc_msgSend)(handle, NSSelectorFromString(@"pid"));
    }
    return nil;
}

// 进程还活着吗。pid 拿不到时返回 YES（不知道就别乱判死）。
- (BOOL)processAlive {
    if (self.borrowed) return YES;
    if (self.pid <= 0) return YES;
    return kill((pid_t)self.pid, 0) == 0;
}

// 面板一选完应用就调用：两个应用的进程会并行启动，建 scene 时直接命中。
// 面板一选完应用就调用：私有 scene 那两个先把进程叫醒，卡片模式什么都不用做。
- (void)prepareProcess {
    if (self.borrowed) return;
    @try { [self ensureProcessReady]; } @catch (id ignored) {}
}

- (void)startWithCompletion:(void (^)(NSError *))completion {
    NSAssert(NSThread.isMainThread, @"main queue only");
    self.failureKind = JBSHostFailureNone;
    if (self.borrowed) { [self buildPausedCardWithCompletion:completion]; return; }
    if (self.scene || !JBSCleanupCanStart(&_cleanup)) {
        self.failureKind = JBSHostFailureProcess;
        completion(JBSError(@"此面板仍有未恢复的会话，请先关闭再重试。"));
        return;
    }
    NSString *reason = [JBSHostedApp unavailableReason];
    if (reason) { self.failureKind = JBSHostFailureUnsupported; completion(JBSError(reason)); return; }

    NSString *step = @"启动应用";
    @try {
        NSString *processError = [self ensureProcessReady];
        if (processError) { completion(JBSError(processError)); return; }
        id handle = self.processHandle;

        step = @"登记进程";
        id manager = JBSObj((id)NSClassFromString(@"FBProcessManager"), @"sharedInstance");
        // 只在系统还不认识这个进程时登记。对已登记的进程重复 register，
        // FrontBoard 会认为状态非法，历史上是拿桌面一起赔的。
        BOOL alreadyKnown = NO;
        if (manager && self.pid > 0 && [manager respondsToSelector:NSSelectorFromString(@"processForPID:")]) {
            id known = ((id (*)(id, SEL, int))objc_msgSend)(manager, NSSelectorFromString(@"processForPID:"), (int)self.pid);
            alreadyKnown = (known != nil);
        }
        NSData *token = handle ? JBSStructReturn(handle, @"auditToken") : nil;
        if (manager && token && !alreadyKnown) JBSCallWithStruct(manager, @"registerProcessForAuditToken:", token);

        step = @"构造 scene 定义";
        // scene 标识必须每次唯一：旧版固定写成 "sceneID:<bundle>-jibo"，销毁后重建
        // 会被 FBSceneManager 当成重复标识拒绝，表现就是"关一次以后这个应用再也开不出来"。
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-jibo-%@",
                        self.bundleID, [NSUUID.UUID.UUIDString substringToIndex:8]];
        id definitionClass = (id)NSClassFromString(@"FBSMutableSceneDefinition");
        id definition = JBSObj(definitionClass, @"definition");
        if (!definition) { self.failureKind = JBSHostFailureUnsupported;
            completion(JBSError(@"FBSMutableSceneDefinition 不可用。")); return; }
        id sceneIdentity = JBSClassObj((id)NSClassFromString(@"FBSSceneIdentity"), @"identityForIdentifier:", self.sceneID);
        id clientIdentity = JBSClassObj((id)NSClassFromString(@"FBSSceneClientIdentity"),
                                        @"identityForProcessIdentity:", JBSObj(handle, @"identity"));
        id specification = JBSObj((id)NSClassFromString(@"UIApplicationSceneSpecification"), @"specification");
        if (!sceneIdentity || !clientIdentity || !specification) {
            self.failureKind = JBSHostFailureSceneRejected;
            completion(JBSError(@"scene 身份或规格构造失败。")); return;
        }
        [definition setValue:sceneIdentity forKey:@"identity"];
        [definition setValue:clientIdentity forKey:@"clientIdentity"];
        [definition setValue:specification forKey:@"specification"];

        step = @"构造 scene 参数";
        id parameters = JBSClassObj((id)NSClassFromString(@"FBSMutableSceneParameters"),
                                    @"parametersForSpecification:", specification);
        id settings = [[NSClassFromString(@"UIMutableApplicationSceneSettings") alloc] init];
        id clientSettings = [[NSClassFromString(@"UIMutableApplicationSceneClientSettings") alloc] init];
        if (!parameters || !settings || !clientSettings) {
            self.failureKind = JBSHostFailureSceneRejected;
            completion(JBSError(@"scene 参数对象创建失败。")); return;
        }
        CGRect pane = self.paneFrame.size.width > 1 ? self.paneFrame : CGRectMake(0, 0, UIScreen.mainScreen.bounds.size.width,
                                                                                 UIScreen.mainScreen.bounds.size.height * 0.5);
        @try {
            // 只推必需键。level / canShowAlerts / persistenceIdentifier 这些
            // 都是 FrontBoard 的私有开关，值不合法时断言直接落在 SpringBoard 里。
            [settings setValue:@(YES) forKey:@"foreground"];
            [settings setValue:@(0) forKey:@"statusBarDisabled"];
            [settings setValue:@(UIInterfaceOrientationPortrait) forKey:@"interfaceOrientation"];
            CGRect render = [self renderFrameForPane:pane];
            [settings setValue:[NSValue valueWithCGRect:render] forKey:@"frame"];
            [settings setValue:[NSValue valueWithUIEdgeInsets:UIEdgeInsetsZero] forKey:@"safeAreaInsetsPortrait"];
            [settings setValue:[NSValue valueWithUIEdgeInsets:UIEdgeInsetsZero] forKey:@"peripheryInsets"];
            id display = [UIScreen.mainScreen respondsToSelector:NSSelectorFromString(@"displayConfiguration")]
                ? JBSObj(UIScreen.mainScreen, @"displayConfiguration") : nil;
            if (display) [settings setValue:display forKey:@"displayConfiguration"];
            [clientSettings setValue:@(UIInterfaceOrientationPortrait) forKey:@"interfaceOrientation"];
            [clientSettings setValue:@0 forKey:@"statusBarStyle"];
        } @catch (NSException *exception) {
            self.failureKind = JBSHostFailureException;
            completion(JBSError([NSString stringWithFormat:@"scene 设置键不受支持：%@", exception.reason]));
            return;
        }
        [parameters setValue:settings forKey:@"settings"];
        [parameters setValue:clientSettings forKey:@"clientSettings"];

        JBSTrace(@"建 scene 前");
        step = @"创建 scene";
        id sceneManager = JBSObj((id)NSClassFromString(@"FBSceneManager"), @"sharedInstance");
        SEL create = NSSelectorFromString(@"createSceneWithDefinition:initialParameters:");
        if (!JBSSig(sceneManager, @"createSceneWithDefinition:initialParameters:", "@", @[@"@", @"@"])) {
            self.failureKind = JBSHostFailureUnsupported;
            completion(JBSError(@"FBSceneManager 创建接口签名不匹配。")); return;
        }
        id scene = ((id (*)(id, SEL, id, id))objc_msgSend)(sceneManager, create, definition, parameters);
        if (!scene) { self.failureKind = JBSHostFailureSceneRejected;
            completion(JBSError(@"系统拒绝为该应用创建 scene。")); return; }
        self.scene = scene;

        JBSTrace(@"呈现 scene");
        step = @"呈现 scene";
        id presentationManager = JBSObj(scene, @"uiPresentationManager");
        id presenter = presentationManager
            ? JBSClassObj(presentationManager, @"createPresenterWithIdentifier:", self.sceneID) : nil;
        if (!presenter) { self.failureKind = JBSHostFailurePresenter;
            [self stop]; completion(JBSError(@"无法为该 scene 建立呈现器。")); return; }
        SEL modify = NSSelectorFromString(@"modifyPresentationContext:");
        if ([presenter respondsToSelector:modify]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(presenter, modify, ^(id context) {
                    @try { [context setValue:@2 forKey:@"appearanceStyle"]; } @catch (id ignored) {}
                });
            } @catch (id ignored) {}
        }
        ((void (*)(id, SEL))objc_msgSend)(presenter, NSSelectorFromString(@"activate"));
        self.presenter = presenter;
        JBSTrace([NSString stringWithFormat:@"呈现器已激活 %@", self.bundleID]);
        UIView *presentationView = JBSObj(presenter, @"presentationView");
        if (![presentationView isKindOfClass:UIView.class]) {
            self.failureKind = JBSHostFailureNoContent;
            [self stop];
            completion(JBSError(@"scene 没有返回可用的画面视图。"));
            return;
        }

        UIView *container = [[UIView alloc] initWithFrame:pane];
        container.clipsToBounds = YES;
        container.layer.cornerRadius = 18;
        container.backgroundColor = UIColor.blackColor;
        presentationView.frame = container.bounds;
        presentationView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [container addSubview:presentationView];
        self.view = container;

        JBSTrace(@"面板已就绪");
        _cleanup.enabledHost = YES;
        completion(nil);
    } @catch (NSException *exception) {
        NSString *message = [NSString stringWithFormat:@"%@ 阶段失败：%@", step, exception.reason ?: @"未知异常"];
        self.failureKind = JBSHostFailureException;
        [self stop];
        completion(JBSError(message));
    }
}

- (BOOL)recoveryFailed { return _cleanup.failed; }

// 用 FBApplicationProcessLaunchTransaction 真正把目标 App 的进程拉起来。
- (BOOL)spawnProcessWithIdentity:(id)identity {
    Class txClass = NSClassFromString(@"FBApplicationProcessLaunchTransaction");
    Class managerClass = NSClassFromString(@"FBProcessManager");
    Class contextClass = NSClassFromString(@"FBMutableProcessExecutionContext");
    if (!txClass || !managerClass || !contextClass) return NO;
    id manager = JBSObj((id)managerClass, @"sharedInstance");
    if (!manager) return NO;
    SEL initSel = NSSelectorFromString(@"initWithProcessIdentity:executionContextProvider:");
    if (![(id)txClass instancesRespondToSelector:initSel]) return NO;
    id allocated = ((id (*)(id, SEL))objc_msgSend)((id)txClass, NSSelectorFromString(@"alloc"));
    id transaction = ((id (*)(id, SEL, id, id))objc_msgSend)(allocated, initSel, identity, ^id{
        id context = ((id (*)(id, SEL))objc_msgSend)((id)contextClass, NSSelectorFromString(@"new"));
        if (!context) return nil;
        @try {
            [context setValue:identity forKey:@"identity"];
            [context setValue:@{} forKey:@"environment"];
            [context setValue:@4 forKey:@"launchIntent"];
        } @catch (id ignored) {}
        SEL launch = NSSelectorFromString(@"launchProcessWithContext:");
        if (![manager respondsToSelector:launch]) return nil;
        return ((id (*)(id, SEL, id))objc_msgSend)(manager, launch, context);
    });
    if (!transaction) return NO;
    SEL begin = NSSelectorFromString(@"begin");
    if (![transaction respondsToSelector:begin]) return NO;
    ((void (*)(id, SEL))objc_msgSend)(transaction, begin);
    return YES;
}

- (BOOL)stop {
    return [self stopKeepingProcess:NO];
}

- (BOOL)stopKeepingProcess:(BOOL)keep {
    NSAssert(NSThread.isMainThread, @"main queue only");
    if (self.borrowed) {
        [self.view removeFromSuperview];
        self.view = nil;
        _cleanup.enabledHost = NO;
        _cleanup.changedForeground = NO;
        _cleanup.failed = NO;
        return YES;
    }
    BOOL sceneStopped = !_cleanup.enabledHost;
    @try {
        if (self.presenter) {
            SEL deactivate = NSSelectorFromString(@"deactivate");
            SEL invalidate = NSSelectorFromString(@"invalidate");
            if ([self.presenter respondsToSelector:deactivate])
                ((void (*)(id, SEL))objc_msgSend)(self.presenter, deactivate);
            if ([self.presenter respondsToSelector:invalidate])
                ((void (*)(id, SEL))objc_msgSend)(self.presenter, invalidate);
            self.presenter = nil;
        }
        // destroyScene 只发一次：对已经销毁的 scene 再调一遍，系统会当非法操作处理。
        if (self.scene && self.sceneID && !self.sceneDestroyed) {
            id sceneManager = JBSObj((id)NSClassFromString(@"FBSceneManager"), @"sharedInstance");
            SEL destroy = NSSelectorFromString(@"destroyScene:withTransitionContext:");
            if ([sceneManager respondsToSelector:destroy]) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(sceneManager, destroy, self.sceneID, nil);
                self.sceneDestroyed = YES;
                sceneStopped = YES;
            }
        }
    } @catch (id ignored) {
        NSLog(@"[JiboSplit] scene teardown exception; retained for retry");
    }
    [self.view removeFromSuperview];
    self.view = nil;
    self.scene = nil;
    // 只有我们自己挂起启动的进程才由我们收尾，用户已经在用的应用不动。
    // keep=YES 时一律不发信号：窗口关掉，应用留在后台，等「结束」按钮统一收。
    if (!keep && self.launchedByUs && self.pid > 0) {
        kill((pid_t)self.pid, SIGTERM);
    }
    self.launchedByUs = NO;
    self.pid = -1;
    BOOL restored = JBSCleanupFinishAttempt(&_cleanup, sceneStopped, YES);
    if (!restored) NSLog(@"[JiboSplit] scene teardown incomplete; stop may be retried");
    return restored;
}

@end
