#import "JBS.h"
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
@property(nonatomic) NSString *sceneID;
@property(nonatomic) id scene;
@property(nonatomic) id presenter;
@property(nonatomic) NSInteger pid;
@property(nonatomic) BOOL launchedByUs;
@property(nonatomic) id processHandle;
@property(nonatomic) id processIdentity;
@property(nonatomic) CGRect paneFrame;
// 借用系统窗口模式用到的状态。
@property(nonatomic, strong) UIView *borrowedView;
@property(nonatomic, weak) UIView *borrowParent;
@property(nonatomic) CGRect borrowFrame;
@property(nonatomic) NSTimer *borrowTimer;
@end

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

- (BOOL)applyFrame:(CGRect)frame {
    id scene = self.scene;
    if (!scene) return NO;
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
            return YES;
        } @catch (id ignored) {}
    }
    SEL three = NSSelectorFromString(@"updateSettings:withTransitionContext:completion:");
    SEL two = NSSelectorFromString(@"updateSettings:withTransitionContext:");
    if ([scene respondsToSelector:three]) {
        ((void (*)(id, SEL, id, id, id))objc_msgSend)(scene, three, settings, nil, nil);
        return YES;
    }
    if ([scene respondsToSelector:two]) {
        ((void (*)(id, SEL, id, id))objc_msgSend)(scene, two, settings, nil);
        return YES;
    }
    return NO;
}

// scene 是否已经真的出画面（contentState==2）。没就绪时上层可以再推一把。
- (BOOL)sceneIsReady {
    if (self.borrowed) return self.borrowedView != nil;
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
    if (self.borrowed) { [self fitBorrowed]; return; }
    if (!self.scene) return;
    [self applyFrame:[self renderFrameForPane:(self.paneFrame.size.width > 1 ? self.paneFrame : self.view.bounds)]];
}

- (void)setPaneFrame:(CGRect)frame {
    [self willChangeValueForKey:@"paneFrame"];
    _paneFrame = frame;
    [self didChangeValueForKey:@"paneFrame"];
    self.view.frame = frame;
    if (self.borrowed) { [self fitBorrowed]; return; }
    self.view.subviews.firstObject.frame = self.view.bounds;
    [self applyFrame:[self renderFrameForPane:frame]];
    [self fitPresentationView];
}

/* ==================== 借用系统窗口模式 ====================
 * 微信（com.tencent.xin）、美团众包这类 App 用 UIScene 生命周期，启动期会校验
 * 自己所在的 UISceneSession 是否由系统登记过。我们自造的私有 FBScene 不在那张表里，
 * 它们要么断言失败自杀，要么让桌面一起崩 —— 参数怎么补都补不完。
 *
 * 所以换一条路：让系统用正规方式把 App 全屏启动起来（scene 完全合法，App 自己正常跑），
 * 然后把它在桌面里已经渲染出来的那个窗口视图（SBApplicationSceneView）整个接到我们的
 * 面板里，再用 transform 等比缩放。
 *
 * 关键点在于视图还留在 SpringBoard 的窗口树里，触摸事件仍然走系统原有的
 * hit-test → scene 转发链路，所以能点、能打字；画面是整屏等比缩小，排版不会错乱。
 */

// 从承载 scene 的视图上反查它属于哪个 App。
static NSString *JBSBundleOfSceneView(UIView *view) {
    if (!view) return nil;
    id handle = nil;
    for (NSString *key in @[@"sceneHandle", @"_sceneHandle"]) {
        @try { handle = [view valueForKey:key]; } @catch (id ignored) { handle = nil; }
        if (handle) break;
    }
    id scene = nil;
    if (handle) {
        for (NSString *key in @[@"scene", @"_scene"]) {
            @try { scene = [handle valueForKey:key]; } @catch (id ignored) { scene = nil; }
            if (scene) break;
        }
    }
    if (!scene) {
        for (NSString *key in @[@"scene", @"_scene"]) {
            @try { scene = [view valueForKey:key]; } @catch (id ignored) { scene = nil; }
            if (scene) break;
        }
    }
    NSString *bundle = nil;
    if (scene) {
        id proc = nil;
        @try { proc = [scene valueForKey:@"clientProcess"]; } @catch (id ignored) {}
        if (proc) { @try { bundle = [proc valueForKey:@"bundleIdentifier"]; } @catch (id ignored) {} }
        if (!bundle.length) { @try { bundle = [scene valueForKey:@"identifier"]; } @catch (id ignored) {} }
    }
    if (!bundle.length && handle) {
        @try { bundle = [handle valueForKey:@"sceneIdentifier"]; } @catch (id ignored) {}
    }
    return [bundle isKindOfClass:NSString.class] ? bundle : nil;
}

// 深度遍历某个窗口，找承载目标 App 的那个 scene 视图。
static UIView *JBSFindSceneViewIn(UIView *root, NSString *bundle, NSInteger depth) {
    if (!root || depth > 22) return nil;
    for (UIView *sub in root.subviews) {
        NSString *cls = NSStringFromClass(sub.class);
        BOOL sceneLike = [cls rangeOfString:@"SceneView"].location != NSNotFound;
        if (sceneLike && sub.bounds.size.width > 80 && sub.bounds.size.height > 80) {
            NSString *own = JBSBundleOfSceneView(sub);
            if ([own isKindOfClass:NSString.class] && [own rangeOfString:bundle].location != NSNotFound)
                return sub;
        }
        UIView *found = JBSFindSceneViewIn(sub, bundle, depth + 1);
        if (found) return found;
    }
    return nil;
}

// 不再按包名拦截任何应用：微信也交给用户直接试，起不来会走 12 秒的提示。
static BOOL JBSIsBlockedBundle(NSString *bundle) {
    (void)bundle;
    return NO;
}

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
        handle = [self waitForHandle:predicate timeout:6.0];
        // 进程刚起来时还要初始化一下才能接 scene 请求，只留很短的缓冲。
        if (handle) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.12]];
    }
    if (!handle)
        return [NSString stringWithFormat:@"拉起应用进程 失败：系统没有为该应用建立进程（%@）。请先手动打开一次再试。", self.bundleID];
    self.processHandle = handle;
    self.processIdentity = identity;
    self.pid = ((int (*)(id, SEL))objc_msgSend)(handle, NSSelectorFromString(@"pid"));
    return nil;
}

// 面板一选完应用就调用：两个应用的进程会并行启动，建 scene 时直接命中。
- (void)prepareProcess {
    // 借用模式下不能提前把进程拉起来：那样系统不会为它建正规 scene，反而拿不到窗口。
    if (self.borrowed) return;
    @try { [self ensureProcessReady]; } @catch (id ignored) {}
}

#pragma mark - 借用系统窗口

// 在所有系统窗口里找目标 App 已经渲染出来的窗口视图。
- (UIView *)locateSystemSceneView {
    for (UIWindow *window in UIApplication.sharedApplication.windows) {
        if (![window isKindOfClass:UIWindow.class]) continue;
        NSString *cls = NSStringFromClass(window.class);
        if ([cls rangeOfString:@"JBS"].location != NSNotFound) continue;   // 我们自己的窗口跳过
        UIView *found = JBSFindSceneViewIn(window, self.bundleID, 0);
        if (found) return found;
    }
    return nil;
}

- (UIView *)waitForSystemSceneView:(NSTimeInterval)timeout {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    do {
        UIView *view = [self locateSystemSceneView];
        if (view) return view;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    } while ([deadline timeIntervalSinceNow] > 0);
    return nil;
}

// 系统最正规的启动口：FBSOpenApplicationService；失败再退到 LSApplicationWorkspace。
- (BOOL)bootSystemApp {
    Class serviceClass = NSClassFromString(@"FBSOpenApplicationService");
    Class optionsClass = NSClassFromString(@"FBSOpenApplicationOptions");
    if (serviceClass && optionsClass) {
        id service = nil;
        SEL endpoint = NSSelectorFromString(@"serviceWithDefaultShellEndpoint");
        if ([serviceClass respondsToSelector:endpoint])
            service = ((id (*)(id, SEL))objc_msgSend)((id)serviceClass, endpoint);
        id options = service ? JBSClassObj((id)optionsClass, @"optionsWithDictionary:", @{}) : nil;
        SEL open = NSSelectorFromString(@"openApplication:withOptions:error:");
        if (service && options && [service respondsToSelector:open]) {
            NSError *error = nil;
            BOOL ok = ((BOOL (*)(id, SEL, id, id, NSError **))objc_msgSend)(service, open,
                                                                            self.bundleID, options, &error);
            JBSTrace([NSString stringWithFormat:@"系统启动 %@ ok=%d err=%@", self.bundleID, ok,
                      error.localizedDescription ?: @"-"]);
            if (ok) return YES;
        }
    }
    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    SEL defaultSel = NSSelectorFromString(@"defaultWorkspace");
    SEL openSel = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (workspaceClass && [workspaceClass respondsToSelector:defaultSel]) {
        id workspace = ((id (*)(id, SEL))objc_msgSend)((id)workspaceClass, defaultSel);
        if (workspace && [workspace respondsToSelector:openSel]) {
            BOOL ok = ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, self.bundleID);
            JBSTrace([NSString stringWithFormat:@"系统启动 %@ 走 workspace ok=%d", self.bundleID, ok]);
            if (ok) return YES;
        }
    }
    return NO;
}

// 把系统那个窗口视图接到我们面板里，缩放成面板大小。
- (void)adoptSceneView:(UIView *)sceneView {
    self.borrowParent = sceneView.superview;
    self.borrowFrame = sceneView.frame;
    [sceneView removeFromSuperview];
    sceneView.transform = CGAffineTransformIdentity;
    CGRect screen = UIScreen.mainScreen.bounds;
    sceneView.frame = CGRectMake(0, 0, screen.size.width, screen.size.height);
    [self.view addSubview:sceneView];
    self.borrowedView = sceneView;
    [self fitBorrowed];
}

// 整屏画面等比缩进面板：排版不重算，但保证完整可见、触摸位置对得上。
- (void)fitBorrowed {
    UIView *sceneView = self.borrowedView;
    if (!sceneView) return;
    CGSize box = self.view.bounds.size;
    CGSize screen = UIScreen.mainScreen.bounds.size;
    if (box.width < 40 || box.height < 40 || screen.width < 40) return;
    CGFloat scale = MIN(box.width / screen.width, box.height / screen.height);
    sceneView.transform = CGAffineTransformMakeScale(scale, scale);
    sceneView.center = CGPointMake(box.width / 2, box.height / 2);
}

// 系统每次重排桌面层级都会把视图抢回去，这里持续看住，被抢走就再拿回来。
- (void)startBorrowWatch {
    [self.borrowTimer invalidate];
    __weak typeof(self) weak = self;
    self.borrowTimer = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *timer) {
        typeof(self) s = weak;
        if (!s || !s.borrowedView) { [timer invalidate]; return; }
        if (s.borrowedView.superview == s.view) return;
        UIView *sceneView = s.borrowedView;
        [sceneView removeFromSuperview];
        [s.view addSubview:sceneView];
        [s fitBorrowed];
        JBSTrace([NSString stringWithFormat:@"系统把 %@ 的窗口抢回去了，已重新接管", s.bundleID]);
    }];
}

- (void)releaseBorrowed {
    [self.borrowTimer invalidate];
    self.borrowTimer = nil;
    UIView *sceneView = self.borrowedView;
    if (!sceneView) return;
    [sceneView removeFromSuperview];
    sceneView.transform = CGAffineTransformIdentity;
    sceneView.frame = self.borrowFrame;
    UIView *parent = self.borrowParent;
    if (parent && parent.window) [parent addSubview:sceneView];   // 还给系统，别留下半个桌面
    self.borrowedView = nil;
    self.borrowParent = nil;
}

- (void)startBorrowedWithCompletion:(void (^)(NSError *))completion {
    JBSTrace([NSString stringWithFormat:@"借用系统窗口 %@", self.bundleID]);
    UIView *sceneView = [self locateSystemSceneView];
    if (!sceneView) {
        BOOL booted = [self bootSystemApp];
        sceneView = [self waitForSystemSceneView:booted ? 8.0 : 5.0];
    }
    if (!sceneView) {
        completion(JBSError([NSString stringWithFormat:
            @"%@ 没能起来：系统启动接口被拒，或起来了但桌面没建出它的窗口。"
            @"先手动打开一次这个应用，再回来重试。", self.bundleID]));
        return;
    }
    CGRect pane = self.paneFrame.size.width > 1 ? self.paneFrame
                                                : CGRectMake(0, 0, UIScreen.mainScreen.bounds.size.width,
                                                             UIScreen.mainScreen.bounds.size.height * 0.5);
    UIView *container = [[UIView alloc] initWithFrame:pane];
    container.clipsToBounds = YES;
    container.backgroundColor = UIColor.blackColor;
    container.layer.cornerRadius = 18;
    container.layer.cornerCurve = kCACornerCurveContinuous;
    self.view = container;
    [self adoptSceneView:sceneView];
    [self startBorrowWatch];
    _cleanup.enabledHost = YES;
    JBSTrace([NSString stringWithFormat:@"借用成功 %@ 视图=%@ 缩放=已套用",
              self.bundleID, NSStringFromClass(sceneView.class)]);
    completion(nil);
}

- (void)startWithCompletion:(void (^)(NSError *))completion {
    NSAssert(NSThread.isMainThread, @"main queue only");
    if (self.borrowed) { [self startBorrowedWithCompletion:completion]; return; }
    if (JBSIsBlockedBundle(self.bundleID)) {
        completion(JBSError(@"微信在私有 scene 里可能把桌面带崩，已被安全开关拦住。到设置页打开“允许微信（可能注销）”再试。"));
        return;
    }
    if (self.scene || !JBSCleanupCanStart(&_cleanup)) {
        completion(JBSError(@"此面板仍有未恢复的会话，请先关闭再重试。"));
        return;
    }
    NSString *reason = [JBSHostedApp unavailableReason];
    if (reason) { completion(JBSError(reason)); return; }

    NSString *step = @"启动应用";
    @try {
        NSString *processError = [self ensureProcessReady];
        if (processError) { completion(JBSError(processError)); return; }
        id handle = self.processHandle;

        step = @"登记进程";
        id manager = JBSObj((id)NSClassFromString(@"FBProcessManager"), @"sharedInstance");
        NSData *token = JBSStructReturn(handle, @"auditToken");
        if (manager && token) JBSCallWithStruct(manager, @"registerProcessForAuditToken:", token);

        step = @"构造 scene 定义";
        self.sceneID = [NSString stringWithFormat:@"sceneID:%@-jibo", self.bundleID];
        id definitionClass = (id)NSClassFromString(@"FBSMutableSceneDefinition");
        id definition = JBSObj(definitionClass, @"definition");
        if (!definition) { completion(JBSError(@"FBSMutableSceneDefinition 不可用。")); return; }
        id sceneIdentity = JBSClassObj((id)NSClassFromString(@"FBSSceneIdentity"), @"identityForIdentifier:", self.sceneID);
        id clientIdentity = JBSClassObj((id)NSClassFromString(@"FBSSceneClientIdentity"),
                                        @"identityForProcessIdentity:", JBSObj(handle, @"identity"));
        id specification = JBSObj((id)NSClassFromString(@"UIApplicationSceneSpecification"), @"specification");
        if (!sceneIdentity || !clientIdentity || !specification) {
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
            completion(JBSError(@"scene 参数对象创建失败。")); return;
        }
        CGRect pane = self.paneFrame.size.width > 1 ? self.paneFrame : CGRectMake(0, 0, UIScreen.mainScreen.bounds.size.width,
                                                                                 UIScreen.mainScreen.bounds.size.height * 0.5);
        @try {
            [settings setValue:@(YES) forKey:@"foreground"];
            [settings setValue:@(YES) forKey:@"canShowAlerts"];
            [settings setValue:@(self.sceneLevel > 0 ? self.sceneLevel : 1) forKey:@"level"];
            [settings setValue:@(0) forKey:@"statusBarDisabled"];
            [settings setValue:@(UIInterfaceOrientationPortrait) forKey:@"interfaceOrientation"];
            CGRect render = [self renderFrameForPane:pane];
            [settings setValue:[NSValue valueWithCGRect:render] forKey:@"frame"];
            [settings setValue:[NSValue valueWithUIEdgeInsets:UIEdgeInsetsZero] forKey:@"safeAreaInsetsPortrait"];
            [settings setValue:[NSValue valueWithUIEdgeInsets:UIEdgeInsetsZero] forKey:@"peripheryInsets"];
            [settings setValue:NSUUID.UUID.UUIDString forKey:@"persistenceIdentifier"];
            id display = [UIScreen.mainScreen respondsToSelector:NSSelectorFromString(@"displayConfiguration")]
                ? JBSObj(UIScreen.mainScreen, @"displayConfiguration") : nil;
            if (display) [settings setValue:display forKey:@"displayConfiguration"];
            [clientSettings setValue:@(UIInterfaceOrientationPortrait) forKey:@"interfaceOrientation"];
            [clientSettings setValue:@0 forKey:@"statusBarStyle"];
        } @catch (NSException *exception) {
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
            completion(JBSError(@"FBSceneManager 创建接口签名不匹配。")); return;
        }
        id scene = ((id (*)(id, SEL, id, id))objc_msgSend)(sceneManager, create, definition, parameters);
        if (!scene) { completion(JBSError(@"系统拒绝为该应用创建 scene。")); return; }
        self.scene = scene;

        JBSTrace(@"呈现 scene");
        step = @"呈现 scene";
        id presentationManager = JBSObj(scene, @"uiPresentationManager");
        id presenter = presentationManager
            ? JBSClassObj(presentationManager, @"createPresenterWithIdentifier:", self.sceneID) : nil;
        if (!presenter) { [self stop]; completion(JBSError(@"无法为该 scene 建立呈现器。")); return; }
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
    NSAssert(NSThread.isMainThread, @"main queue only");
    if (self.borrowed) {
        [self releaseBorrowed];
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
        if (self.scene && self.sceneID) {
            id sceneManager = JBSObj((id)NSClassFromString(@"FBSceneManager"), @"sharedInstance");
            SEL destroy = NSSelectorFromString(@"destroyScene:withTransitionContext:");
            if ([sceneManager respondsToSelector:destroy]) {
                ((void (*)(id, SEL, id, id))objc_msgSend)(sceneManager, destroy, self.sceneID, nil);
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
    if (self.launchedByUs && self.pid > 0) {
        kill((pid_t)self.pid, SIGTERM);
        self.launchedByUs = NO;
    }
    self.pid = -1;
    BOOL restored = JBSCleanupFinishAttempt(&_cleanup, sceneStopped, YES);
    if (!restored) NSLog(@"[JiboSplit] scene teardown incomplete; stop may be retried");
    return restored;
}

@end
