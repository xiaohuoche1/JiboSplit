#import "JBS.h"
#import "../Core/JBSLayout.h"
#import "../Core/JBSSession.h"
#import <objc/message.h>
#include <string.h>

static CGRect cg(JBSRect r) { return CGRectMake(r.x,r.y,r.w,r.h); }
static JBSRect jr(CGRect r) { return (JBSRect){r.origin.x,r.origin.y,r.size.width,r.size.height}; }

// 0.2.0-alpha3
// 设备上看不到按钮时，唯一能拿到的证据就是"SpringBoard 到底跑到哪一步"。
// 这里把每一步写回偏好域 com.jiboteng.split 的 LastStatus 键（不写文件，避开沙盒），
// 设置页读同一个域显示出来 —— 用户截图即可定位，不需要连电脑抓日志。
static NSString *const JBSBuildTag = @"0.2.0-alpha3";
static NSString *const JBSDomainName = @"com.jiboteng.split";
static NSMutableDictionary *gJBStatus;

static NSString *JBSOnOff(BOOL v) { return v ? @"开" : @"关"; }

static void JBSStatus(NSString *key, NSString *value) {
    if (!gJBStatus) gJBStatus = [NSMutableDictionary dictionary];
    if (value.length) gJBStatus[key] = value; else [gJBStatus removeObjectForKey:key];
    NSDateFormatter *fmt = [NSDateFormatter new];
    fmt.dateFormat = @"HH:mm:ss";
    NSMutableString *out = [NSMutableString stringWithFormat:@"%@ 已注入 %@", [fmt stringFromDate:NSDate.date], JBSBuildTag];
    for (NSString *k in @[@"开关", @"窗口", @"按钮", @"动作"]) {
        NSString *v = gJBStatus[k];
        if (v.length) [out appendFormat:@"\n%@：%@", k, v];
    }
    CFPreferencesSetAppValue((__bridge CFStringRef)@"LastStatus",
                             (__bridge CFStringRef)[NSString stringWithString:out],
                             (__bridge CFStringRef)JBSDomainName);
    CFPreferencesAppSynchronize((__bridge CFStringRef)JBSDomainName);
}

@interface JBSOverlayWindow : UIWindow @end
@implementation JBSOverlayWindow
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e {
    if (self.rootViewController.presentedViewController) return [super pointInside:p withEvent:e];
    for (UIView *v in self.rootViewController.view.subviews)
        if (!v.hidden && v.alpha>0.01 && [v pointInside:[v convertPoint:p fromView:self] withEvent:e]) return YES;
    return NO;
}
@end

@interface JBSController () {
    JBSSession _session;
}
@property(nonatomic) JBSOverlayWindow *window;
@property(nonatomic,weak) UIWindow *previousKey;
@property(nonatomic) UIButton *launcher;
@property(nonatomic) UIView *stage;
@property(nonatomic) UIView *paneA;
@property(nonatomic) UIView *paneB;
@property(nonatomic) UIView *divider;
@property(nonatomic) UIButton *bar;
@property(nonatomic) UIButton *closeButton;
@property(nonatomic) UIButton *resizeHandle;
@property(nonatomic) JBSHostedApp *first;
@property(nonatomic) JBSHostedApp *second;
@property(nonatomic) BOOL floating;
@property(nonatomic) double ratio;
@property(nonatomic) CGRect floatingFrame;
@property(nonatomic) BOOL recoveryFailed;
@property(nonatomic) NSTimer *placeTimer;
@property(nonatomic) BOOL launcherInHost;
@property(nonatomic, copy) NSString *lastPlaceNote;
- (BOOL)stopSession;
@end

@implementation JBSController
+ (instancetype)shared { static JBSController *s; static dispatch_once_t once; dispatch_once(&once,^{s=[self new];}); return s; }
- (instancetype)init {
    if ((self=[super init])) {
        JBSSessionInit(&_session); _ratio=.5;
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(orientationChanged:) name:UIDeviceOrientationDidChangeNotification object:nil];
    }
    return self;
}
- (void)orientationChanged:(NSNotification *)n {
    // Do not stretch an unverified scene transform across orientation changes.
    // Exit the experimental session; tester can reopen after rotation.
    [self closeSession];
    self.window.frame=UIScreen.mainScreen.bounds;
}
- (BOOL)locked {
    Class c=NSClassFromString(@"SBLockScreenManager");
    SEL shared=NSSelectorFromString(@"sharedInstance"), locked=NSSelectorFromString(@"isUILocked");
    if (![c respondsToSelector:shared]) return YES;
    id manager=((id(*)(id,SEL))objc_msgSend)(c,shared);
    NSMethodSignature *m=[manager methodSignatureForSelector:locked];
    if (![manager respondsToSelector:locked] || !m || strcmp(m.methodReturnType,@encode(BOOL))) return YES;
    return ((BOOL(*)(id,SEL))objc_msgSend)(manager,locked);
}
- (BOOL)optedIn {
    CFStringRef domain=CFSTR("com.jiboteng.split");
    CFPreferencesAppSynchronize(domain);
    BOOL enabled=CFPreferencesGetAppBooleanValue(CFSTR("Enabled"),domain,NULL);
    BOOL consent=CFPreferencesGetAppBooleanValue(CFSTR("ExperimentalConsent"),domain,NULL);
    return enabled && consent && ![self locked];
}
// iOS 13 之后窗口要挂到 scene 上才会参与合成；SpringBoard 里拿不到 scene 时，
// 孤儿窗口在部分系统上完全不显示 —— 这就是"开关开了却没有按钮"的一种可能。
- (UIWindowScene *)activeScene {
    UIWindowScene *fallback=nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        if (s.activationState==UISceneActivationStateForegroundActive) return (UIWindowScene *)s;
        if (!fallback) fallback=(UIWindowScene *)s;
    }
    return fallback;
}
// 兜底：把自己的窗口挂不上 scene 时，直接把按钮塞进 SpringBoard 当前可见的窗口。
- (UIWindow *)hostWindow {
    UIWindow *best=nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes) {
        if (![s isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w==self.window || w.isHidden || w.alpha<0.01 || w.bounds.size.height<200) continue;
            if (!best || w.windowLevel>best.windowLevel) best=w;
        }
    }
    if (!best) for (UIWindow *w in UIApplication.sharedApplication.windows)
        if (w!=self.window && !w.isHidden && w.bounds.size.height>=200) { best=w; break; }
    return best;
}
- (void)ensureWindow {
    if (self.window) return;
    UIWindowScene *scene=[self activeScene];
    JBSOverlayWindow *w = scene ? [[JBSOverlayWindow alloc] initWithWindowScene:scene]
                               : [[JBSOverlayWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    w.frame=UIScreen.mainScreen.bounds;
    // 2001 高于桌面图标、Dock 与 App 窗口，按钮才不会被压在最底下。
    w.windowLevel=UIWindowLevelAlert+1.0;
    w.backgroundColor=UIColor.clearColor;
    UIViewController *root=[UIViewController new];
    root.view.backgroundColor=UIColor.clearColor;
    w.rootViewController=root;
    self.window=w;
    UIButton *launcher=[UIButton buttonWithType:UIButtonTypeSystem];
    launcher.frame=CGRectMake(12,190,64,46);
    launcher.backgroundColor=UIColor.systemIndigoColor;
    launcher.layer.cornerRadius=15;
    launcher.layer.shadowColor=UIColor.blackColor.CGColor;
    launcher.layer.shadowOpacity=0.28;
    launcher.layer.shadowRadius=7;
    launcher.layer.shadowOffset=CGSizeMake(0,2);
    launcher.titleLabel.font=[UIFont boldSystemFontOfSize:16];
    [launcher setTitle:@"分屏" forState:UIControlStateNormal];
    [launcher setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    launcher.accessibilityLabel=@"季伯分屏实验控制";
    [launcher addTarget:self action:@selector(showMenu) forControlEvents:UIControlEventTouchUpInside];
    self.launcher=launcher;
    [root.view addSubview:launcher];
    JBSStatus(@"窗口",[NSString stringWithFormat:@"新建 层=%.0f 场景=%@ 场景总数=%lu",
                     w.windowLevel, scene?@"有":@"无",
                     (unsigned long)UIApplication.sharedApplication.connectedScenes.count]);
}
- (void)attachLauncherToHostWindow {
    if (!self.launcher) return;
    UIWindow *host=[self hostWindow];
    if (!host || !host.rootViewController) { JBSStatus(@"按钮",@"找不到可挂靠的桌面窗口"); return; }
    if (self.launcher.superview!=host.rootViewController.view) {
        [self.launcher removeFromSuperview];
        [host.rootViewController.view addSubview:self.launcher];
    }
    CGRect b=host.bounds, f=self.launcher.frame;
    f.origin.x=MAX(8,MIN(f.origin.x,b.size.width-f.size.width-8));
    f.origin.y=MAX(80,MIN(f.origin.y,b.size.height-f.size.height-20));
    self.launcher.frame=f;
    JBSStatus(@"按钮",[NSString stringWithFormat:@"挂到桌面窗口 %.0f,%.0f 层=%.0f",f.origin.x,f.origin.y,host.windowLevel]);
}
/* 唯一目标是"按钮真的显示在桌面上"：优先挂到桌面正在显示的那个窗口（真实可见、
 * 一定参与合成），拿不到才退回自己的悬浮层。位置每 1.5 秒校准一次，
 * 这样在设置里刚拨开开关、随后退回桌面时按钮也会出现，不需要再注销。 */
- (void)placeLauncher {
    if (!self.window || !self.launcher) return;
    if (self.stage) { self.launcher.hidden=YES; return; }
    UIWindow *host=[self hostWindow];
    UIView *own=self.window.rootViewController.view;
    UIView *target = host.rootViewController.view ?: own;
    if (!target) return;
    if (self.launcher.superview!=target) {
        [self.launcher removeFromSuperview];
        [target addSubview:self.launcher];
    }
    self.launcher.hidden=NO;
    CGRect b=target.bounds, f=self.launcher.frame;
    f.origin.x=MAX(8,MIN(f.origin.x,b.size.width-f.size.width-8));
    f.origin.y=MAX(80,MIN(f.origin.y,b.size.height-f.size.height-20));
    self.launcher.frame=f;
    BOOL inHost = (target!=own);
    self.launcherInHost=inHost;
    // 只在落点真正变化时回写一次，避免每 1.5 秒同步一次偏好域。
    NSString *note = inHost
        ? [NSString stringWithFormat:@"桌面窗口内 %.0f,%.0f 层=%.0f",f.origin.x,f.origin.y,host.windowLevel]
        : [NSString stringWithFormat:@"仅在自有悬浮层 场景=%@",self.window.windowScene?@"有":@"无"];
    if (!self.lastPlaceNote || ![note isEqualToString:self.lastPlaceNote]) {
        self.lastPlaceNote=note;
        JBSStatus(@"按钮",note);
    }
}
- (void)startPlaceTimer {
    if (self.placeTimer) return;
    __weak typeof(self) weak=self;
    NSTimer *t=[NSTimer timerWithTimeInterval:1.5 repeats:YES block:^(NSTimer *timer){ [weak placeLauncher]; }];
    [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
    self.placeTimer=t;
}
- (void)reloadPreferences {
    NSAssert(NSThread.isMainThread,@"main queue only");
    BOOL enabled=CFPreferencesGetAppBooleanValue(CFSTR("Enabled"),CFSTR("com.jiboteng.split"),NULL);
    BOOL consent=CFPreferencesGetAppBooleanValue(CFSTR("ExperimentalConsent"),CFSTR("com.jiboteng.split"),NULL);
    BOOL in=[self optedIn];
    JBSStatus(@"开关",[NSString stringWithFormat:@"启用=%@ 风险=%@ 锁定=%@ 判定=%@",
                     JBSOnOff(enabled),JBSOnOff(consent),JBSOnOff([self locked]),in?@"通过":@"不通过"]);
    if (!in) {
        [self.placeTimer invalidate]; self.placeTimer=nil;
        [self stopSession];
        self.window.hidden=!(self.recoveryFailed && ![self locked]);
        return;
    }
    [self ensureWindow];
    self.window.hidden=NO;
    [self startPlaceTimer];
    [self placeLauncher];
    // 窗口刚建好时 scene 可能还没绑上，2 秒后再确认一次。
    __weak typeof(self) weak=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) s=weak; if (!s || s.window.hidden) return;
        if (!s.window.windowScene) [s attachLauncherToHostWindow];
    });
}
- (void)present:(UIViewController *)vc {
    if (![self optedIn] && !(self.recoveryFailed && ![self locked])) return;
    if (self.window.rootViewController.presentedViewController) return;
    self.previousKey=nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) if (w.isKeyWindow && w!=self.window) self.previousKey=w;
    [self.window makeKeyAndVisible];
    [self.window.rootViewController presentViewController:vc animated:YES completion:nil];
}
- (void)restoreKey { if (self.previousKey && !self.previousKey.hidden) [self.previousKey makeKeyWindow]; self.previousKey=nil; }
- (void)showError:(NSString *)text {
    JBSStatus(@"动作",[NSString stringWithFormat:@"被拒绝：%@",text]);
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"季伯分屏 · 实验工程" message:text preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weak=self;
    [a addAction:[UIAlertAction actionWithTitle:@"知道了" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){[weak restoreKey];}]];
    [self present:a];
}
- (void)showMenu {
    if (self.recoveryFailed) {
        if ([self locked]) return;
        if (![self stopSession]) [self showError:@"恢复仍未完成，已保留原会话，不能新建分屏。请点“重试恢复”；仍失败请关闭两个目标应用，必要时重启桌面。关闭开关不代表恢复成功。"];
        else if (![self optedIn]) self.window.hidden=YES;
        return;
    }
    if (![self optedIn]) return;
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"季伯分屏 · 尚未实机验证" message:@"只在已备份且可进入安全模式的测试机上启用。应用触摸、键盘与恢复均未验证。" preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weak=self;
    [a addAction:[UIAlertAction actionWithTitle:@"上下分屏" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[weak restoreKey]; dispatch_async(dispatch_get_main_queue(),^{[weak askApps:NO];});}]];
    [a addAction:[UIAlertAction actionWithTitle:@"悬浮小窗" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x){[weak restoreKey]; dispatch_async(dispatch_get_main_queue(),^{[weak askApps:YES];});}]];
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){[weak restoreKey];}]];
    [self present:a];
}
- (void)askApps:(BOOL)floating {
    NSString *reason=[JBSHostedApp unavailableReason];
    if (reason) { [self showError:reason]; return; }
    UIAlertController *a=[UIAlertController alertControllerWithTitle:@"选择两个应用（工程版）" message:@"先分别正常打开两个应用，再输入各自 Bundle ID。不支持同一应用双开。不支持的系统将直接拒绝启动。" preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *placeholder in @[@"主应用 Bundle ID",@"第二应用 Bundle ID"]) [a addTextFieldWithConfigurationHandler:^(UITextField *t){t.placeholder=placeholder;t.autocorrectionType=UITextAutocorrectionTypeNo;t.autocapitalizationType=UITextAutocapitalizationTypeNone;}];
    __weak typeof(self) weak=self;
    [a addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *x){[weak restoreKey];}]];
    __weak UIAlertController *input=a;
    [a addAction:[UIAlertAction actionWithTitle:@"实验启动" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x){
        NSString *first=[input.textFields[0].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *second=[input.textFields[1].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        [weak restoreKey];
        dispatch_async(dispatch_get_main_queue(),^{[weak startFirst:first second:second floating:floating];});
    }]];
    [self present:a];
}
- (void)startFirst:(NSString *)a second:(NSString *)b floating:(BOOL)floating {
    if (![self optedIn]) return;
    if (!a.length || !b.length || [a isEqualToString:b] || [a isEqualToString:@"com.apple.springboard"] || [b isEqualToString:@"com.apple.springboard"]) {
        [self showError:@"需要两个不同且非 SpringBoard 的有效 Bundle ID。"]; return;
    }
    if (![self stopSession]) {
        [self showError:@"原会话未恢复，禁止启动新会话。请点“重试恢复”，仍失败请关闭目标应用或重启桌面。"];
        return;
    }
    uint64_t token=JBSSessionBeginStart(&_session);
    if (!token) return;
    JBSStatus(@"动作",[NSString stringWithFormat:@"启动 %@ + %@（%@）",a,b,floating?@"悬浮小窗":@"上下分屏"]);
    self.floating=floating;
    self.first=[[JBSHostedApp alloc] initWithBundleID:a];
    self.second=[[JBSHostedApp alloc] initWithBundleID:b];
    __weak typeof(self) weak=self;
    JBSHostedApp *first=self.first, *second=self.second;
    [first startWithCompletion:^(NSError *error){
        typeof(self) owner=weak;
        if (!owner || !JBSSessionIsCurrent(&owner->_session,token)) { [first stop]; return; }
        if (error) { [owner closeSession]; [owner showError:error.localizedDescription]; return; }
        [second startWithCompletion:^(NSError *error2){
            typeof(self) controller=weak;
            if (!controller || !JBSSessionIsCurrent(&controller->_session,token)) { [first stop]; [second stop]; return; }
            if (error2 || !first.view || !second.view || ![controller optedIn]) {
                [controller closeSession];
                if (error2) [controller showError:error2.localizedDescription];
                return;
            }
            if (!JBSSessionCompleteStart(&controller->_session,token,true)) { [controller closeSession]; return; }
            [controller buildStage];
        }];
    }];
}
- (UIButton *)button:(NSString *)text action:(SEL)action {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:text forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.backgroundColor=UIColor.systemIndigoColor;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside]; return b;
}
- (void)buildStage {
    self.stage=[[UIView alloc] initWithFrame:self.window.bounds];
    self.stage.backgroundColor=UIColor.blackColor;
    self.paneA=[UIView new]; self.paneB=[UIView new];
    self.paneA.clipsToBounds=YES; self.paneB.clipsToBounds=YES;
    [self.paneA addSubview:self.first.view]; [self.paneB addSubview:self.second.view];
    [self.stage addSubview:self.paneA]; [self.stage addSubview:self.paneB];
    self.divider=[UIView new]; self.divider.backgroundColor=UIColor.systemIndigoColor;
    [self.divider addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragDivider:)]];
    [self.stage addSubview:self.divider];
    self.bar=[self button:@"拖动 · 切换模式" action:@selector(toggleMode)];
    [self.bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragWindow:)]];
    self.closeButton=[self button:@"关闭" action:@selector(closeSession)];
    self.resizeHandle=[self button:@"↘" action:@selector(noop)];
    [self.resizeHandle addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)]];
    [self.stage addSubview:self.bar]; [self.stage addSubview:self.closeButton]; [self.stage addSubview:self.resizeHandle];
    self.floatingFrame=CGRectMake(90,180,240,360);
    self.launcher.hidden=YES;
    [self.window.rootViewController.view addSubview:self.stage];
    [self layoutStage];
}
- (void)noop {}
- (JBSInsets)safe {
    UIEdgeInsets i=self.window.safeAreaInsets;
    return (JBSInsets){i.top,i.left,i.bottom,i.right};
}
- (void)layoutStage {
    if (!self.stage) return;
    JBSRect bounds=jr(self.stage.bounds); JBSInsets safe=[self safe];
    // Reserve a 44pt toolbar so close is never obscured by hosted app content.
    JBSRect usable=JBSUsableRect(bounds,safe);
    double toolbar=fmin(44,usable.h);
    self.bar.frame=CGRectMake(usable.x,usable.y,MAX(0,usable.w-72),toolbar);
    self.closeButton.frame=CGRectMake(usable.x+MAX(0,usable.w-72),usable.y,fmin(72,usable.w),toolbar);
    safe.top+=toolbar;
    if (self.floating) {
        self.paneA.frame=cg(JBSUsableRect(bounds,safe));
        self.floatingFrame=cg(JBSFloatingRect(bounds,safe,jr(self.floatingFrame)));
        self.paneB.frame=self.floatingFrame;
        self.paneB.layer.cornerRadius=14;
        self.divider.hidden=YES; self.resizeHandle.hidden=NO;
        CGRect f=self.floatingFrame;
        self.resizeHandle.frame=CGRectMake(CGRectGetMaxX(f)-44,CGRectGetMaxY(f)-44,44,44);
        // Toolbar pan moves the window; pane remains interactive for the app.
        [self.bar setTitle:@"拖动小窗 · 点此分屏" forState:UIControlStateNormal];
    } else {
        JBSLayout layout=JBSSplitLayout(bounds,safe,self.ratio,22);
        self.paneA.frame=cg(layout.first); self.paneB.frame=cg(layout.second);
        self.divider.frame=cg(layout.divider); self.divider.hidden=NO;
        self.paneB.layer.cornerRadius=0; self.resizeHandle.hidden=YES;
        [self.bar setTitle:@"切换为悬浮小窗" forState:UIControlStateNormal];
    }
    // 0.2.0：scene 由我们自己创建，直接把面板尺寸作为 scene 的 frame 下发，
    // 应用会按面板真实尺寸重新布局，不再用 transform 缩放整幅画面。
    for (UIView *pane in @[self.paneA,self.paneB]) {
        JBSHostedApp *hosted=pane==self.paneA ? self.first : self.second;
        hosted.view.transform=CGAffineTransformIdentity;
        hosted.view.frame=pane.bounds;
        [hosted setPaneFrame:pane.bounds];
    }
}
- (void)toggleMode { self.floating=!self.floating; [self layoutStage]; }
- (void)dragDivider:(UIPanGestureRecognizer *)g {
    CGPoint delta=[g translationInView:self.stage];
    double h=MAX(1,self.stage.bounds.size.height-[self safe].top-[self safe].bottom-44-22);
    self.ratio=JBSClamp(self.ratio+delta.y/h,.25,.75);
    [g setTranslation:CGPointZero inView:self.stage]; [self layoutStage];
}
- (void)dragWindow:(UIPanGestureRecognizer *)g {
    if (!self.floating) return;
    CGPoint d=[g translationInView:self.stage];
    self.floatingFrame=CGRectOffset(self.floatingFrame,d.x,d.y);
    [g setTranslation:CGPointZero inView:self.stage]; [self layoutStage];
}
- (void)resizeWindow:(UIPanGestureRecognizer *)g {
    CGPoint d=[g translationInView:self.stage]; CGRect r=self.floatingFrame;
    r.size.width+=d.x; r.size.height+=d.y; self.floatingFrame=r;
    [g setTranslation:CGPointZero inView:self.stage]; [self layoutStage];
}
- (BOOL)stopSession {
    NSAssert(NSThread.isMainThread,@"main queue only");
    uint64_t token=_session.generation;
    JBSSessionBeginStop(&_session,token);
    BOOL firstStopped=!self.first || [self.first stop];
    BOOL secondStopped=!self.second || [self.second stop];
    if (firstStopped) self.first=nil;
    if (secondStopped) self.second=nil;
    [self.stage removeFromSuperview]; self.stage=nil;
    self.paneA=nil; self.paneB=nil; self.bar=nil; self.closeButton=nil; self.resizeHandle=nil; self.divider=nil;
    BOOL restored=JBSCleanupFinishSession(&_session,token,firstStopped,secondStopped);
    self.recoveryFailed=!restored;
    self.launcher.hidden=NO;
    self.launcher.frame=CGRectMake(12,190,restored ? 64 : 104,46);
    [self.launcher setTitle:restored ? @"分屏" : @"重试恢复" forState:UIControlStateNormal];
    [self.window.rootViewController dismissViewControllerAnimated:NO completion:nil];
    [self restoreKey];
    [self placeLauncher];
    return restored;
}
- (void)closeSession {
    if (![self stopSession] && ![self locked]) {
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.recoveryFailed) [self showError:@"恢复未完成；原会话与恢复状态已保留，禁止新建。请点“重试恢复”；仍失败请关闭目标应用，必要时重启桌面。关闭开关不代表恢复成功。"];
        });
    }
}
@end
