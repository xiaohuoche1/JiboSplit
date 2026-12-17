#import "JBS.h"
#import "../Core/JBSLayout.h"
#import "../Core/JBSSession.h"
#import <objc/message.h>
#include <string.h>

static CGRect cg(JBSRect r) { return CGRectMake(r.x,r.y,r.w,r.h); }
static JBSRect jr(CGRect r) { return (JBSRect){r.origin.x,r.origin.y,r.size.width,r.size.height}; }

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
- (void)reloadPreferences {
    NSAssert(NSThread.isMainThread,@"main queue only");
    if (![self optedIn]) {
        [self stopSession];
        self.window.hidden=!(self.recoveryFailed && ![self locked]);
        return;
    }
    if (!self.window) {
        self.window=[[JBSOverlayWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        self.window.windowLevel=UIWindowLevelNormal+10;
        UIViewController *root=[UIViewController new]; root.view.backgroundColor=UIColor.clearColor;
        self.window.rootViewController=root;
        self.launcher=[UIButton buttonWithType:UIButtonTypeSystem];
        self.launcher.frame=CGRectMake(12,180,56,44);
        self.launcher.backgroundColor=UIColor.systemIndigoColor;
        self.launcher.layer.cornerRadius=15;
        [self.launcher setTitle:@"分屏" forState:UIControlStateNormal];
        [self.launcher setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        self.launcher.accessibilityLabel=@"季伯分屏实验控制";
        [self.launcher addTarget:self action:@selector(showMenu) forControlEvents:UIControlEventTouchUpInside];
        [root.view addSubview:self.launcher];
    }
    self.window.hidden=NO;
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
    // Scaling changes host display geometry only; it does not certify the
    // private host's touch transform or make applications support iPad layout.
    for (UIView *pane in @[self.paneA,self.paneB]) {
        UIView *host=pane==self.paneA ? self.first.view : self.second.view;
        host.transform=CGAffineTransformIdentity;
        CGSize logical=UIScreen.mainScreen.bounds.size;
        host.bounds=(CGRect){CGPointZero,logical};
        CGFloat scale=MIN(pane.bounds.size.width/MAX(1,logical.width),pane.bounds.size.height/MAX(1,logical.height));
        host.transform=CGAffineTransformMakeScale(scale,scale);
        host.center=CGPointMake(CGRectGetMidX(pane.bounds),CGRectGetMidY(pane.bounds));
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
    self.launcher.frame=CGRectMake(12,180,restored ? 56 : 104,44);
    [self.launcher setTitle:restored ? @"分屏" : @"重试恢复" forState:UIControlStateNormal];
    [self.window.rootViewController dismissViewControllerAnimated:NO completion:nil];
    [self restoreKey];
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
