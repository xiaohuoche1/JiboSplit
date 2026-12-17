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
@property(nonatomic) CGRect paneFrame;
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
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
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

- (void)setPaneFrame:(CGRect)frame {
    [self willChangeValueForKey:@"paneFrame"];
    _paneFrame = frame;
    [self didChangeValueForKey:@"paneFrame"];
    self.view.frame = frame;
    self.view.subviews.firstObject.frame = self.view.bounds;
    [self applyFrame:frame];
}

- (void)startWithCompletion:(void (^)(NSError *))completion {
    NSAssert(NSThread.isMainThread, @"main queue only");
    if (self.scene || !JBSCleanupCanStart(&_cleanup)) {
        completion(JBSError(@"此面板仍有未恢复的会话，请先关闭再重试。"));
        return;
    }
    NSString *reason = [JBSHostedApp unavailableReason];
    if (reason) { completion(JBSError(reason)); return; }

    NSString *step = @"启动应用";
    @try {
        id identity = JBSClassObj(NSClassFromString(@"RBSProcessIdentity"),
                                  @"identityForEmbeddedApplicationIdentifier:", self.bundleID);
        if (!identity) { completion(JBSError(@"无法为这个 Bundle ID 生成进程身份。")); return; }
        id predicate = JBSClassObj(NSClassFromString(@"RBSProcessPredicate"), @"predicateMatchingIdentity:", identity);
        if (!predicate) { completion(JBSError(@"无法生成进程查询条件。")); return; }

        id handle = [self waitForHandle:predicate timeout:0.3];
        if (!handle) {
            // 没在跑：以挂起方式拉起，不让它抢前台。
            step = @"挂起启动应用";
            id app = UIApplication.sharedApplication;
            SEL launch = NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
            if ([app respondsToSelector:launch])
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(app, launch, self.bundleID, YES);
            self.launchedByUs = YES;
            handle = [self waitForHandle:predicate timeout:4.0];
        }
        if (!handle) {
            completion(JBSError([NSString stringWithFormat:@"%@ 失败：系统没有为该应用建立进程（%@）。请先手动打开一次再试。", step, self.bundleID]));
            return;
        }
        self.pid = ((int (*)(id, SEL))objc_msgSend)(handle, NSSelectorFromString(@"pid"));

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
            [settings setValue:@1 forKey:@"level"];
            [settings setValue:@(0) forKey:@"statusBarDisabled"];
            [settings setValue:@(UIInterfaceOrientationPortrait) forKey:@"interfaceOrientation"];
            [settings setValue:[NSValue valueWithCGRect:CGRectMake(0, 0, pane.size.width, pane.size.height)] forKey:@"frame"];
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

        step = @"创建 scene";
        id sceneManager = JBSObj((id)NSClassFromString(@"FBSceneManager"), @"sharedInstance");
        SEL create = NSSelectorFromString(@"createSceneWithDefinition:initialParameters:");
        if (!JBSSig(sceneManager, @"createSceneWithDefinition:initialParameters:", "@", @[@"@", @"@"])) {
            completion(JBSError(@"FBSceneManager 创建接口签名不匹配。")); return;
        }
        id scene = ((id (*)(id, SEL, id, id))objc_msgSend)(sceneManager, create, definition, parameters);
        if (!scene) { completion(JBSError(@"系统拒绝为该应用创建 scene。")); return; }
        self.scene = scene;

        step = @"呈现 scene";
        id presentationManager = JBSObj(scene, @"uiPresentationManager");
        id presenter = presentationManager
            ? JBSClassObj(presentationManager, @"createPresenterWithIdentifier:", self.sceneID) : nil;
        if (!presenter) { [self stop]; completion(JBSError(@"无法为该 scene 建立呈现器。")); return; }
        ((void (*)(id, SEL))objc_msgSend)(presenter, NSSelectorFromString(@"activate"));
        self.presenter = presenter;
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

        _cleanup.enabledHost = YES;
        completion(nil);
    } @catch (NSException *exception) {
        NSString *message = [NSString stringWithFormat:@"%@ 阶段失败：%@", step, exception.reason ?: @"未知异常"];
        [self stop];
        completion(JBSError(message));
    }
}

- (BOOL)recoveryFailed { return _cleanup.failed; }

- (BOOL)stop {
    NSAssert(NSThread.isMainThread, @"main queue only");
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
