#import "JBS.h"
#import "JBSAppPicker.h"
#import "JBSNotice.h"
#import "JBSSheet.h"
#import <signal.h>
#import "JBSFavorites.h"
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
static NSString *const JBSBuildTag = @"0.7.8";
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

void JBSTrace(NSString *step) {
    JBSStatus(@"引擎",step);
    // 注销会连进程一起带走，把最后几步写进文件，重启后还能查到崩在哪。
    @try {
        NSDateFormatter *fmt=[NSDateFormatter new];
        fmt.dateFormat=@"HH:mm:ss";
        NSString *line=[NSString stringWithFormat:@"%@ %@\n",[fmt stringFromDate:NSDate.date],step ?: @""];
        NSString *dir=@"/var/mobile/Library/JiboSplit";
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES
                                                 attributes:nil error:NULL];
        NSString *path=[dir stringByAppendingPathComponent:@"trace.log"];
        NSMutableString *log=[NSMutableString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding
                                                                error:NULL] ?: [NSMutableString string];
        [log appendString:line];
        // 只留最后 200 行，避免无限长。
        NSArray *lines=[log componentsSeparatedByString:@"\n"];
        if (lines.count > 200) log=[[lines subarrayWithRange:NSMakeRange(lines.count-200,200)]
                                    componentsJoinedByString:@"\n"].mutableCopy;
        [log writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    } @catch (id ignored) {}
}

/* 悬浮小窗模式下舞台只占窗口那一块，空白处必须把触摸交回桌面，
 * 否则整个屏幕都会被一层透明视图吃掉。 */
@interface JBSStageView : UIView
@property(nonatomic) BOOL passThrough;
@property(nonatomic) CGFloat topPassHeight;   // 顶部这段不拦触摸，留给下拉控制中心
@property(nonatomic) CGRect yieldRect;        // 这块让给侧边短柄，舞台不许吃
- (BOOL)jbs_acceptsPoint:(CGPoint)point;
@end
@implementation JBSStageView
- (BOOL)jbs_acceptsPoint:(CGPoint)point {
    if (!CGRectIsEmpty(self.yieldRect) && CGRectContainsPoint(self.yieldRect, point)) return NO;
    if (point.y < self.topPassHeight) return NO;
    if (!self.passThrough) return YES;
    for (UIView *v in self.subviews) {
        if (v.hidden || v.alpha<=0.01) continue;
        if ([v pointInside:[v convertPoint:point fromView:self] withEvent:nil]) return YES;
    }
    return NO;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (!CGRectIsEmpty(self.yieldRect) && CGRectContainsPoint(self.yieldRect, point)) return nil;
    UIView *hit=[super hitTest:point withEvent:event];
    if (self.passThrough && hit==self) return nil;
    return hit;
}
@end

/* 分隔条只有 3pt 高，直接点根本点不到：把纵向触摸热区扩到 ±22pt。 */
@interface JBSDividerView : UIView @end
@implementation JBSDividerView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGRect r = self.bounds;
    // 横向只留中间 70%：两侧各 15% 让给上下两块面板，别再抢它们底部的按钮。
    CGFloat side = r.size.width * 0.15;
    r.origin.x += side;
    r.size.width = MAX(1, r.size.width - side * 2);
    r.origin.y -= 22;
    r.size.height += 44;
    return CGRectContainsPoint(r, point);
}
@end

@interface JBSOverlayWindow : UIWindow
@property(nonatomic,weak) id swipeOwner;      // JBSController
@property(nonatomic) BOOL swipeEnabled;       // 切到别的应用全屏时关掉，别抢 Home 手势
@property(nonatomic) BOOL jbsExitWanted;      // 分屏且开了"底部上滑退出"时为真
@end
@implementation JBSOverlayWindow {
    CGPoint _swipeStart;
    BOOL _swipeTracking;
}
// 手势会被 SpringBoard 的 Home 手势抢掉，sendEvent 是最后一道必经之路。
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches && self.swipeOwner && (self.swipeEnabled || self.jbsExitWanted)) {
        NSSet<UITouch *> *touches = [event allTouches];
        UITouch *touch = touches.count == 1 ? touches.anyObject : nil;
        if (touch) {
            CGPoint p = [touch locationInView:self];
            CGFloat h = self.bounds.size.height;
            if (touch.phase == UITouchPhaseBegan) {
                _swipeStart = p;
                _swipeTracking = (p.y > h - 150);
                if (_swipeTracking) JBSTrace([NSString stringWithFormat:@"上滑判定：窗口收到触摸 y=%.0f", p.y]);
            } else if (touch.phase == UITouchPhaseMoved) {
                if (_swipeTracking && p.y < _swipeStart.y - 24) {
                    _swipeTracking = NO;
                    JBSTrace(@"上滑判定：窗口侧判定为底部上滑");
                    [(id)self.swipeOwner performSelector:@selector(overlaySwipeUpExit)];
                }
            } else {
                _swipeTracking = NO;
            }
        }
    }
    [super sendEvent:event];
}

// 系统键盘只挂到 key window 上：允许本窗口短暂接管 key，输入法才有机会弹出来。
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)pointInside:(CGPoint)p withEvent:(UIEvent *)e {
    if (self.rootViewController.presentedViewController) return [super pointInside:p withEvent:e];
    UIView *root=self.rootViewController.view;
    for (UIView *v in root.subviews)
        if (!v.hidden && v.alpha>0.01 && [v pointInside:[v convertPoint:p fromView:self] withEvent:e]) return YES;
    // 舞台挂在窗口本体上：悬浮单窗时只有窗口/工具条那块接触摸，空白处透回桌面。
    for (UIView *v in self.subviews) {
        if (v==root || v.hidden || v.alpha<=0.01) continue;
        if ([v isKindOfClass:JBSStageView.class]) {
            if ([(JBSStageView *)v jbs_acceptsPoint:[v convertPoint:p fromView:self]]) return YES;
            continue;
        }
        if ([v pointInside:[v convertPoint:p fromView:self] withEvent:e]) return YES;
    }
    return NO;
}
@end

@interface JBSController () <UIGestureRecognizerDelegate> {
    JBSSession _session;
}
@property(nonatomic) JBSOverlayWindow *window;
@property(nonatomic) UIButton *launcher;
@property(nonatomic) UIView *cornerHot;
@property(nonatomic) UIPanGestureRecognizer *cornerPan;
@property(nonatomic) UIView *edgeHot;      // 边缘呼出热区
@property(nonatomic) UIView *edgeHandle;   // 边缘短柄
@property(nonatomic) UIPanGestureRecognizer *edgePan;
@property(nonatomic) UILongPressGestureRecognizer *edgeLong;
@property(nonatomic) BOOL edgeDidLongPress;
@property(nonatomic) UIView *stage;
@property(nonatomic) UIView *paneA;
@property(nonatomic) UIView *paneB;
@property(nonatomic) UIView *divider;
@property(nonatomic) UIView *grip;      // 悬浮窗顶部拖动条（按住即可移动窗口）
@property(nonatomic) UIButton *bar;
@property(nonatomic) UIButton *closeButton;
@property(nonatomic) UIButton *killButton;   // 一键结束我们拉起的应用进程
@property(nonatomic) BOOL liveDrag;          // 正在拖分隔条：只动视图，不下发 scene 尺寸
@property(nonatomic) UIView *statusFill;     // 顶栏磨砂材质
@property(nonatomic) UIView *dividerPill;    // 分隔条中间的小抓手
@property(nonatomic) UIView *resizeHandle;        // 右下角缩放
@property(nonatomic) UIView *resizeHandleLeft;    // 左下角缩放
@property(nonatomic) UIButton *peekLeftButton;    // 小窗顶栏左端：贴到左边隐藏
@property(nonatomic) UIButton *peekRightButton;   // 小窗顶栏右端：贴到右边隐藏
@property(nonatomic) CGFloat peekOffset;          // 贴边后整体横移的距离，0 = 完全显示
@property(nonatomic) UIButton *orderButton;      // 分屏顶栏：交换上下
@property(nonatomic) UIButton *floatButton;      // 分屏顶栏：转悬浮小窗
@property(nonatomic) UIButton *swapButton;        // 悬浮窗外围中间：换应用
@property(nonatomic) UIButton *fullButton;        // 悬浮窗外围：当前面板切到全屏
@property(nonatomic) UIView *banner;       // 悬浮窗顶部的细横幅（拖动 + 按钮位）
@property(nonatomic) UIView *splitShell;       // 上下分屏整块（横幅+两个面板），圆角只圆在外层
@property(nonatomic) NSTimer *keyboardTimer;
@property(nonatomic) CGFloat keyboardInset;
@property(nonatomic) BOOL riskConfirmed;
@property(nonatomic) BOOL swipeExitFired;
@property(nonatomic) UIPanGestureRecognizer *swipeUpExit;   // 挂在窗口上，pane 吃掉触摸也能收到
@property(nonatomic) UIButton *collapseTag;  // 悬浮窗贴边后收起的图标标签
@property(nonatomic) UIButton *homePill;        // 切到全屏应用时，右侧那颗"回分屏"胶囊（真按钮才对 setTitle:forState: 有效）
@property(nonatomic, copy) NSString *nativeOnlyBundle;  // 当前正走系统原生窗格的应用
@property(nonatomic) BOOL collapsed;
@property(nonatomic) UITapGestureRecognizer *statusBarTap;   // 双击状态栏呼出
@property(nonatomic, weak) UIWindow *keyBeforeKeyboard;
@property(nonatomic, copy) NSString *pendingFirst;   // 面板里先点的那个 App
@property(nonatomic) BOOL soloPane;          // 拖到顶/底退出单侧后，剩下那个铺满
@property(nonatomic) JBSHostedApp *first;
@property(nonatomic) JBSHostedApp *second;
// 关了窗口但按规定留在后台的进程：@{pid, bundle}，只有「结束」按钮能收它们。
@property(nonatomic) NSMutableArray<NSDictionary *> *orphanProcs;
@property(nonatomic) BOOL floating;
@property(nonatomic) double ratio;
@property(nonatomic) CGRect floatingFrame;
@property(nonatomic) BOOL recoveryFailed;
@property(nonatomic) BOOL crashGuard;   // 上一次会话把桌面带崩过，未确认前不再自动重试
@property(nonatomic) NSTimer *placeTimer;
@property(nonatomic) CGFloat appliedHandleLen;   // 上次真正排进界面的短柄长度
@property(nonatomic) BOOL launcherInHost;
@property(nonatomic) BOOL keyboardRelay;
@property(nonatomic) UIView *exitHot;    // 底部上滑退出的热区
@property(nonatomic) UIView *exitBar;    // 底部小白条
@property(nonatomic) CGFloat edgeStartY;
@property(nonatomic, copy) NSString *lastPlaceNote;
- (BOOL)stopSession;
- (BOOL)stopSessionKeepingApps:(BOOL)keep;
@end

static BOOL JBSLaunchBundleOffMain(NSString *bundle);

@implementation JBSController
+ (instancetype)shared { static JBSController *s; static dispatch_once_t once; dispatch_once(&once,^{s=[self new];}); return s; }
- (instancetype)init {
    if ((self=[super init])) {
        JBSSessionInit(&_session); _ratio=.5;
        JBSPurgeFloatingPairs();
        JBSResetCompatRecordsOnce();
        /* 上一次会话没有正常收尾 = 桌面被重启过（我们把它带崩了）。
         * 记下这个事实，下次启动前先问一句，避免反复注销。 */
        BOOL unfinished=CFPreferencesGetAppBooleanValue(CFSTR("SessionActive"),CFSTR("com.jiboteng.split"),NULL);
        if (unfinished) {
            CFPreferencesSetAppValue(CFSTR("SessionActive"), (__bridge CFPropertyListRef)@NO, CFSTR("com.jiboteng.split"));
            CFPreferencesSetAppValue(CFSTR("CrashGuard"), (__bridge CFPropertyListRef)@YES, CFSTR("com.jiboteng.split"));
            CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
            _crashGuard=YES;
        }
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(orientationChanged:) name:UIDeviceOrientationDidChangeNotification object:nil];
    }
    return self;
}
- (void)orientationChanged:(NSNotification *)n {
    // 旧版这里直接 closeSession：用户只是把手机转个方向，整个分屏就没了，
    // 而且 stopSession 里的 removeObserver:self 还把监听一并卸掉，之后再也不响应旋转。
    // 现在改成跟着重新排版，会话保持不动。
    if (!self.stage) { self.window.frame=UIScreen.mainScreen.bounds; return; }
    __weak typeof(self) weak=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.18*NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        typeof(self) s=weak; if (!s || !s.stage) return;
        s.window.frame=UIScreen.mainScreen.bounds;
        [s layoutStage];
        JBSStatus(@"窗口",@"旋转后已重新排版");
    });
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
    return enabled && ![self locked];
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
    // 层级别压过系统 UI：只比桌面高一点，控制中心/通知中心才盖得下来。
    // 比 App 窗口高一层：App 全屏时短柄/贴边标签仍然看得见、点得到。
    w.windowLevel=UIWindowLevelNormal+9.0;
    w.backgroundColor=UIColor.clearColor;
    UIViewController *root=[UIViewController new];
    root.view.backgroundColor=UIColor.clearColor;
    w.rootViewController=root;
    w.swipeOwner=self;
    self.window=w;
    // 切到全屏应用（微信这类）时，桌上只留这一颗胶囊，点它回分屏。
    UIButton *homePill=[UIButton buttonWithType:UIButtonTypeSystem];
    homePill.backgroundColor=[UIColor colorWithWhite:1 alpha:0.9];
    homePill.layer.cornerRadius=15;
    homePill.layer.shadowColor=UIColor.blackColor.CGColor;
    homePill.layer.shadowOpacity=0.25;
    homePill.layer.shadowRadius=8;
    homePill.layer.shadowOffset=CGSizeMake(0,2);
    homePill.titleLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    [homePill setTitle:@"分屏" forState:UIControlStateNormal];
    [homePill setTitleColor:[UIColor colorWithWhite:0.1 alpha:1] forState:UIControlStateNormal];
    [homePill addTarget:self action:@selector(backToSplit) forControlEvents:UIControlEventTouchUpInside];
    homePill.hidden=YES;
    self.homePill=homePill;
    [w addSubview:homePill];
    UIPanGestureRecognizer *pillPan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragHomePill:)];
    pillPan.cancelsTouchesInView=NO;   // 让按钮的点击和拖动共存
    [homePill addGestureRecognizer:pillPan];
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
    // 左下角向内滑呼出（不是点按，必须先滑出一段距离才触发，避免误触）。
    // 屏幕边缘的一根短柄：右边缘向左轻扫呼出（可换到左侧），上下拖动调高度。
    id edgePref=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("SwipeEdgeRight"),
                                                                CFSTR("com.jiboteng.split"));
    BOOL rightEdge = edgePref ? [edgePref boolValue] : YES;
    // 尺寸按屏幕缩放：小屏不显得粗，大屏不显得细。
    CGFloat scale=MIN(w.bounds.size.width, w.bounds.size.height)/844.0;
    scale=MAX(0.9, MIN(1.25, scale));
    CGFloat handleLen=140;
    id hl=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("ShortHandleLength"),
                                                          CFSTR("com.jiboteng.split"));
    if ([hl respondsToSelector:@selector(doubleValue)]) handleLen=[hl doubleValue];
    handleLen=JBSClamp(handleLen,60,220);
    CGFloat hotH=handleLen*scale, hotW=44*scale;
    CGFloat centerY=[self swipeHandleY];
    CGRect hotFrame = rightEdge ? CGRectMake(w.bounds.size.width-hotW, centerY-hotH/2, hotW, hotH)
                                : CGRectMake(0, centerY-hotH/2, hotW, hotH);
    UIView *edge=[[UIView alloc] initWithFrame:hotFrame];
    edge.backgroundColor=UIColor.clearColor;
    edge.autoresizingMask=rightEdge ? (UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleLeftMargin)
                                    : (UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleRightMargin);
    UIPanGestureRecognizer *edgePan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(edgePan:)];
    [edge addGestureRecognizer:edgePan];
    self.edgeHot=edge;
    self.edgePan=edgePan;
    UILongPressGestureRecognizer *edgeLong=[[UILongPressGestureRecognizer alloc]
                                            initWithTarget:self action:@selector(toggleEdgeSide:)];
    edgeLong.minimumPressDuration=0.45;
    self.edgeLong=edgeLong;
    [edge addGestureRecognizer:edgeLong];
    // 放回根视图：窗口级别的独立子视图拿不到触摸事件。
    [root.view addSubview:edge];
    // 短柄本体：深色胶囊兜底 + 白色竖条，深浅背景都看得清。
    CGFloat pillW=8*scale, pillH=64*scale;
    UIView *pill=[[UIView alloc] initWithFrame:CGRectMake(rightEdge ? hotW-pillW-4 : 4,
                                                         hotH/2-pillH/2, pillW, pillH)];
    pill.backgroundColor=[UIColor colorWithWhite:0 alpha:0.48];
    pill.layer.cornerRadius=pillW/2;
    pill.layer.borderWidth=0.5;
    pill.layer.borderColor=[UIColor colorWithWhite:1 alpha:0.35].CGColor;
    pill.userInteractionEnabled=NO;
    UIView *bar=[[UIView alloc] initWithFrame:CGRectMake((pillW-3)/2, 9*scale, 3, pillH-18*scale)];
    bar.backgroundColor=[UIColor colorWithWhite:1 alpha:0.92];
    bar.layer.cornerRadius=2;
    bar.tag=901;
    [pill addSubview:bar];
    [edge addSubview:pill];
    self.edgeHandle=pill;
    [self layoutEdgeHandle];   // 以后统一按偏好重排，滑块改了立刻生效
    JBSStatus(@"窗口",[NSString stringWithFormat:@"新建 层=%.0f 场景=%@ 场景总数=%lu",
                     w.windowLevel, scene?@"有":@"无",
                     (unsigned long)UIApplication.sharedApplication.connectedScenes.count]);
}
/* 输入法只挂到 key window 上：App 在私有 scene 里打字时，把我们的窗口临时
 * 变成 key，并把键盘窗口抬到面板之上，输入法才会真的弹出来。 */
- (void)installKeyboardRelay {
    if (self.keyboardRelay) return;
    self.keyboardRelay=YES;
    NSNotificationCenter *c=NSNotificationCenter.defaultCenter;
    [c addObserver:self selector:@selector(keyboardWillShow:) name:UIKeyboardWillShowNotification object:nil];
    [c addObserver:self selector:@selector(keyboardWillHide:) name:UIKeyboardWillHideNotification object:nil];
}

- (BOOL)keyboardRelayEnabled {
    return CFPreferencesGetAppBooleanValue(CFSTR("KeyboardKeyWindow"),CFSTR("com.jiboteng.split"),NULL);
}

- (void)keyboardWillShow:(NSNotification *)note {
    if (!self.stage || ![self keyboardRelayEnabled]) return;
    UIWindow *current=UIApplication.sharedApplication.keyWindow;
    if (current && current!=self.window) self.keyBeforeKeyboard=current;
    [self.window makeKeyWindow];
    [self.stage bringSubviewToFront:self.stage];
    // 键盘是系统自己的窗口，层级常低于我们的面板，抬到面板之上才看得见。
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        NSString *name=NSStringFromClass(w.class);
        if (![name containsString:@"Keyboard"]) continue;
        if (w.windowLevel < self.window.windowLevel) w.windowLevel=self.window.windowLevel+1;
        w.hidden=NO;
    }
}

- (void)keyboardWillHide:(NSNotification *)note {
    if (!self.stage) return;
    UIWindow *old=self.keyBeforeKeyboard;
    self.keyBeforeKeyboard=nil;
    if (old && old!=self.window) [old makeKeyWindow];
}

// 双击状态栏呼出：不占任何屏幕空间，也不会被系统手势抢走。
- (void)installStatusBarGesture {}   // 双击状态栏呼出已下线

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
// 通知有可能没送到（Preferences 写盘时机/roothide 容器），所以定时器里再比一次。
- (void)syncHandlePrefDrift {
    if (!self.edgeHot) return;
    CGFloat len=[self shortHandleLength];
    if (fabs(len-self.appliedHandleLen)<0.5) return;
    [self layoutEdgeHandle];
}

- (void)placeLauncher {
    [self syncHandlePrefDrift];
    if (!self.window || !self.launcher) return;
    self.edgeHot.hidden = (self.stage != nil);
    // 桌面上不放任何按钮，呼出只走边缘短柄。
    self.launcher.hidden = YES;
    self.launcher.userInteractionEnabled = NO;
}

- (void)startKeyboardWatch {
    if (self.keyboardTimer) return;
    __weak typeof(self) weak=self;
    NSTimer *t=[NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *timer){
        typeof(self) s=weak; if (!s) return;
        if (!s.stage) return;
        CGFloat kb=[s keyboardOverlap];
        if (fabs(kb-s.keyboardInset) > 1.0) { s.keyboardInset=kb; [s layoutStage]; }
    }];
    self.keyboardTimer=t;
    [NSRunLoop.mainRunLoop addTimer:t forMode:NSRunLoopCommonModes];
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
    BOOL in=[self optedIn];
    JBSStatus(@"开关",[NSString stringWithFormat:@"启用=%@ 锁定=%@ 判定=%@",
                     JBSOnOff(enabled),JBSOnOff([self locked]),in?@"通过":@"不通过"]);
    if (!in) {
        [self.placeTimer invalidate]; self.placeTimer=nil;
        [self stopSession];
        self.window.hidden=!(self.recoveryFailed && ![self locked]);
        return;
    }
    [self ensureWindow];
    self.window.hidden=NO;
    [self layoutEdgeHandle];   // 设置里改了短柄长度/左右边，这里立刻重排
    [self startPlaceTimer];
    [self placeLauncher];
    // 窗口刚建好时 scene 可能还没绑上，2 秒后再确认一次。
    __weak typeof(self) weak=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) s=weak; if (!s || s.window.hidden) return;
        if (!s.window.windowScene) [s attachLauncherToHostWindow];
    });
}
- (void)showError:(NSString *)text {
    JBSStatus(@"动作",[NSString stringWithFormat:@"被拒绝：%@",text]);
    [JBSNotice showIn:self.window.rootViewController.view
                title:@"季伯分屏 · 实验工程"
              message:text
              actions:@[@{@"title":@"知道了",@"handler":^{}}]];
}
// 上次会话没正常结束（SpringBoard 重启）就把目标应用记成高风险。
- (void)absorbCrashIfNeeded {
    NSString *pending=JBSPendingStart();
    if (!pending.length) return;
    NSArray<NSString *> *parts=[pending componentsSeparatedByString:@"|"];
    NSMutableArray<NSString *> *escalated=[NSMutableArray array];
    for (NSUInteger i = 0; i < MIN((NSUInteger)2, parts.count); i++) {
        NSString *bundle=parts[i];
        if (![bundle isKindOfClass:NSString.class] || !bundle.length) continue;
        JBSMarkRiskyApp(bundle);
        JBSBumpCrashCountForBundle(bundle);
        // 同一应用把桌面带崩两次才降级：崩一次可能只是偶发，留一次重试机会。
        if (JBSCrashCountForBundle(bundle) >= 2) {
            JBSMarkNativeOnly(bundle);
            [escalated addObject:JBSAppDisplayName(bundle)];
        }
    }
    JBSSetPendingStart(nil);
    if (escalated.count)
        JBSStatus(@"动作",[NSString stringWithFormat:@"%@ 多次带崩桌面，已改为卡片模式，不再尝试放进窗口", [escalated componentsJoinedByString:@"、"]]);
    else
        JBSStatus(@"动作",@"上次启动把桌面带崩了，已记下这两个应用");
}

- (void)showMenu {
    [self absorbCrashIfNeeded];
    if (self.recoveryFailed) {
        if ([self locked]) return;
        if (![self stopSession]) [self showError:@"恢复仍未完成，已保留原会话，不能新建分屏。请点“重试恢复”；仍失败请关闭两个目标应用，必要时重启桌面。关闭开关不代表恢复成功。"];
        else if (![self optedIn]) self.window.hidden=YES;
        return;
    }
    if (![self optedIn]) return;
    JBSStatus(@"动作",@"呼出分屏面板");
    // 收藏优先，其次全部应用：面板里用两个标签分开展示。
    NSMutableArray<NSString *> *favorites=[NSMutableArray array];
    for (NSString *bundle in JBSStarredApps())
        if ([bundle isKindOfClass:NSString.class] && bundle.length && ![favorites containsObject:bundle])
            [favorites addObject:bundle];
    // 老版本的快捷组合里出现过的应用也放进收藏，不丢掉用户以前的入口。
    for (NSDictionary *pair in JBSQuickPairs()) {
        for (NSString *key in @[@"a",@"b"]) {
            NSString *bundle=pair[key];
            if (![bundle isKindOfClass:NSString.class] || !bundle.length) continue;
            if (![favorites containsObject:bundle]) [favorites addObject:bundle];
        }
    }
    NSMutableArray<NSString *> *installed=[NSMutableArray array];
    for (NSDictionary *app in JBSInstalledAppList()) {
        NSString *bundle=app[@"id"];
        if ([bundle isKindOfClass:NSString.class] && bundle.length) [installed addObject:bundle];
    }
    __weak typeof(self) weak=self;
    // 面板放在窗口最上层：先把舞台让开，关掉面板再还原。
    BOOL hadStage=(self.stage!=nil);
    if (hadStage) self.stage.hidden=YES;
    // 清掉可能残留的旧面板，避免叠影挡住点击。
    for (UIView *v in self.window.subviews) {
        if ([v isKindOfClass:JBSSplitSheet.class] || [v isKindOfClass:JBSNotice.class] ||
            [v isKindOfClass:JBSAppPicker.class]) [v removeFromSuperview];
    }
    JBSSplitSheet *sheet=[JBSSplitSheet showIn:self.window
                                     floating:self.floating
                                    favorites:favorites
                                    installed:installed
                                 pendingFirst:self.pendingFirst];
    sheet.onClose=^{
        typeof(self) s=weak; if (!s) return;
        if (!hadStage) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.22*NSEC_PER_SEC)),
                       dispatch_get_main_queue(),^{
            typeof(self) s2=weak; if (!s2) return;
            if (s2.pendingFirst.length || !s2.stage) return;   // 正在选第二个，别把舞台放出来
            s2.stage.hidden=NO;
        });
    };
    sheet.onPickFullScreen=^(NSString *bundleID){
        typeof(self) s=weak; if (!s) return;
        [s openAppFullScreen:bundleID];
    };
    sheet.onKill=^{
        typeof(self) s=weak; if (!s) return;
        [s killHostedProcesses];
    };
    sheet.onCancelSession=^{
        typeof(self) s=weak; if (!s) return;
        s.pendingFirst=nil;
        [s closeSession];
    };
    sheet.onPendingFirst=^(NSString *bundleID){
        typeof(self) s=weak; if (!s) return;
        s.pendingFirst=bundleID;
    };
    sheet.onModeChange=^(BOOL floating){
        typeof(self) s=weak; if (!s) return;
        s.floating=floating;
    };
    sheet.onPickApp=^(NSString *bundleID,BOOL floating){
        typeof(self) s=weak; if (!s) return;
        if (floating) { s.pendingFirst=nil; [s startFirst:bundleID second:nil floating:YES]; return; }
        // 面板里已经点过第一个应用，这次点的就是第二个（面板原地切换，不再重开）。
        NSString *first=s.pendingFirst.length ? s.pendingFirst : bundleID;
        s.pendingFirst=nil;
        [s startFirst:first second:bundleID floating:NO];
    };
}

- (void)askApps:(BOOL)floating {
    NSString *reason=[JBSHostedApp unavailableReason];
    if (reason) { [self showError:reason]; return; }
    // SpringBoard 没有键盘焦点、modal 也不可靠：直接用普通视图列出已安装应用点选两次。
    JBSStatus(@"动作",floating?@"选择应用（悬浮小窗）":@"选择应用（上下分屏）");
    for (UIView *v in self.window.rootViewController.view.subviews) {
        if ([v isKindOfClass:JBSAppPicker.class]) [v removeFromSuperview];
    }
    JBSAppPicker *picker=[[JBSAppPicker alloc] initWithFrame:self.window.rootViewController.view.bounds];
    NSString *preset=self.pendingFirst;
    picker.singlePick=(floating || preset.length>0);   // 有预选就只挑第二个
    __weak typeof(self) weak=self;
    picker.onCancel=^{
        typeof(self) s=weak; if (!s) return;
        s.pendingFirst=nil;
        JBSStatus(@"动作",@"取消选择应用");
    };
    picker.onPick=^(NSString *first,NSString *second){
        typeof(self) s=weak; if (!s) return;
        NSString *a=preset.length ? preset : first;
        NSString *b=preset.length ? first : second;
        s.pendingFirst=nil;
        [s startFirst:a second:b floating:floating];
    };
    [picker showIn:self.window.rootViewController.view];
}
// 这几个应用在私有 scene 里容易把桌面带崩（一崩就是注销）。
/* 只有"实测过接不上画面"的应用才走原生窗格。以前这里按包名前缀硬编码了
 * com.tencent.xin / com.meituan. / com.apple.AppStore，结果这三个前缀下的所有应用
 * 连一次私有 scene 都不会尝试，永远只显示占位卡片——这就是"微信、美团众包调不出来"。
 * 现在完全按记录（且记录带时效、可一键清空），没有任何包名黑名单。 */
- (BOOL)isNativeOnlyApp:(NSString *)bundle {
    if (!bundle.length) return NO;
    return JBSIsNativeOnly(bundle);
}

// 崩过一次的应用：只在真正要托管它时提醒一句，不再直接把它挡在门外。
- (BOOL)isRiskyBundle:(NSString *)bundle {
    if (!bundle.length) return NO;
    return [JBSRiskyApps() containsObject:bundle];
}

- (id)fbSceneManagerShared {
    Class cls=NSClassFromString(@"FBSceneManager");
    if (!cls || ![cls respondsToSelector:NSSelectorFromString(@"sharedInstance")]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)((id)cls, NSSelectorFromString(@"sharedInstance"));
}

// 在系统 scene 表里找某个 App 的 scene（原生启动后它就在这里面）。
- (id)findSystemSceneForBundle:(NSString *)bundle {
    id mgr=[self fbSceneManagerShared];
    if (!mgr) return nil;
    NSArray *all=nil;
    for (NSString *key in @[@"scenes", @"_scenes", @"allScenes", @"sceneMap", @"_sceneMap"]) {
        @try {
            id v=[mgr valueForKey:key];
            if ([v isKindOfClass:NSArray.class]) { all=(NSArray *)v; break; }
            if ([v isKindOfClass:NSDictionary.class]) { all=[(NSDictionary *)v allValues]; break; }
        } @catch (id ignored) {}
    }
    for (id scene in all) {
        NSString *bid=nil;
        @try {
            id proc=[scene valueForKey:@"clientProcess"];
            if (proc) bid=[proc valueForKey:@"bundleIdentifier"];
        } @catch (id ignored) {}
        if (!bid.length) {
            @try { bid=[scene valueForKey:@"identifier"]; } @catch (id ignored) {}
        }
        if ([bid isKindOfClass:NSString.class] && [bid rangeOfString:bundle].location!=NSNotFound) return scene;
    }
    return nil;
}

// 直接改系统里那个 App 的 scene 尺寸：App 会当成窗口被缩放，正常重排，不用重开。
- (BOOL)applyFrame:(CGRect)frame toScene:(id)scene {
    if (!scene) return NO;
    SEL sel=NSSelectorFromString(@"updateSettingsWithBlock:");
    if (![scene respondsToSelector:sel]) return NO;
    @try {
        ((void (*)(id, SEL, id))objc_msgSend)(scene, sel, ^(id settings) {
            @try { [settings setValue:[NSValue valueWithCGRect:frame] forKey:@"frame"]; } @catch (id ignored) {}
        });
        return YES;
    } @catch (id ignored) { return NO; }
}

// SpringBoard 里最可靠的启动入口是 SBUIController，LSApplicationWorkspace 经常直接返回 NO。
- (BOOL)openAppAnyWay:(NSString *)bundle {
    Class uic=NSClassFromString(@"SBUIController");
    if (uic && [uic respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id ctrl=((id (*)(id, SEL))objc_msgSend)((id)uic, NSSelectorFromString(@"sharedInstance"));
        SEL sel=NSSelectorFromString(@"_launchApplicationOrAlertBundleForDisplayIdentifier:");
        if (ctrl && [ctrl respondsToSelector:sel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(ctrl, sel, bundle);
                JBSTrace([NSString stringWithFormat:@"启动 %@ 走 SBUIController", bundle]);
                return YES;
            } @catch (id ignored) {}
        }
        SEL sel2=NSSelectorFromString(@"launchApplicationWithIdentifier:animated:");
        if (ctrl && [ctrl respondsToSelector:sel2]) {
            @try {
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(ctrl, sel2, bundle, NO);
                JBSTrace([NSString stringWithFormat:@"启动 %@ 走 SBUIController(旧)", bundle]);
                return YES;
            } @catch (id ignored) {}
        }
    }
    // UIApplication 的私有启动口（桌面进程里可用）。
    Class appCls=NSClassFromString(@"UIApplication");
    if (appCls) {
        id shared=((id (*)(id, SEL))objc_msgSend)((id)appCls, NSSelectorFromString(@"sharedApplication"));
        SEL launchSel=NSSelectorFromString(@"launchApplicationWithIdentifier:suspended:");
        if (shared && [shared respondsToSelector:launchSel]) {
            @try {
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(shared, launchSel, bundle, NO);
                JBSTrace([NSString stringWithFormat:@"启动 %@ 走 UIApplication launchApplication", bundle]);
                return YES;
            } @catch (id ignored) {}
        }
    }
    // 模拟点桌面图标：SBIconController 是最贴近"人点一下"的路径。
    Class iconCtrlClass=NSClassFromString(@"SBIconController");
    if (iconCtrlClass && [iconCtrlClass respondsToSelector:NSSelectorFromString(@"sharedInstance")]) {
        id iconCtrl=((id (*)(id, SEL))objc_msgSend)((id)iconCtrlClass, NSSelectorFromString(@"sharedInstance"));
        id model=nil;
        @try { model=[iconCtrl valueForKey:@"model"]; } @catch (id ignored) {}
        id icon=nil;
        if (model && [model respondsToSelector:NSSelectorFromString(@"applicationIconForBundleIdentifier:")])
            @try {
                icon=((id (*)(id, SEL, id))objc_msgSend)(model,
                        NSSelectorFromString(@"applicationIconForBundleIdentifier:"), bundle);
            } @catch (id ignored) {}
        if (icon) {
            for (NSString *name in @[@"_launchAppForIcon:", @"launchIcon:", @"_launchAppForIcon:animated:"]) {
                SEL sel=NSSelectorFromString(name);
                if (![iconCtrl respondsToSelector:sel]) continue;
                @try {
                    if ([name hasSuffix:@"animated:"])
                        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(iconCtrl, sel, icon, NO);
                    else
                        ((void (*)(id, SEL, id))objc_msgSend)(iconCtrl, sel, icon);
                    JBSTrace([NSString stringWithFormat:@"启动 %@ 走 SBIconController %@", bundle, name]);
                    return YES;
                } @catch (id ignored) {}
            }
        }
    }
    // FBSOpenApplicationService：系统服务层，失败会回错误而不是静默。
    Class svcClass=NSClassFromString(@"FBSOpenApplicationService");
    if (svcClass) {
        id svc=nil;
        @try {
            SEL withEndpoint=NSSelectorFromString(@"serviceWithDefaultShellEndpoint");
            if ([svcClass respondsToSelector:withEndpoint])
                svc=((id (*)(id, SEL))objc_msgSend)((id)svcClass, withEndpoint);
            if (!svc && [svcClass respondsToSelector:NSSelectorFromString(@"sharedInstance")])
                svc=((id (*)(id, SEL))objc_msgSend)((id)svcClass, NSSelectorFromString(@"sharedInstance"));
        } @catch (id ignored) {}
        Class optClass=NSClassFromString(@"FBSOpenApplicationOptions");
        if (svc && optClass) {
            @try {
                id options=((id (*)(id, SEL, id))objc_msgSend)((id)optClass,
                                                             NSSelectorFromString(@"optionsWithDictionary:"), @{});
                NSError *error=nil;
                SEL open=NSSelectorFromString(@"openApplication:withOptions:error:");
                if ([svc respondsToSelector:open]) {
                    BOOL ok=((BOOL (*)(id, SEL, id, id, NSError **))objc_msgSend)(svc, open, bundle, options, &error);
                    JBSTrace([NSString stringWithFormat:@"启动 %@ 走 FBSOpenApplicationService ok=%d err=%@",
                              bundle, ok, error.localizedDescription ?: @"-"] );
                    if (ok) return YES;
                }
            } @catch (id ignored) {}
        }
    }
    // 最后才是 LSApplicationWorkspace。
    Class wsClass=NSClassFromString(@"LSApplicationWorkspace");
    id workspace=nil;
    if (wsClass && [wsClass respondsToSelector:NSSelectorFromString(@"defaultWorkspace")])
        workspace=((id (*)(id, SEL))objc_msgSend)((id)wsClass, NSSelectorFromString(@"defaultWorkspace"));
    SEL openSel=NSSelectorFromString(@"openApplicationWithBundleID:");
    if (workspace && [workspace respondsToSelector:openSel]) {
        @try {
            BOOL ok=((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, openSel, bundle);
            JBSTrace([NSString stringWithFormat:@"启动 %@ 走 LSApplicationWorkspace ok=%d", bundle, ok]);
            if (ok) return YES;
        } @catch (id ignored) {}
    }
    Class appClass=NSClassFromString(@"UIApplication");
    if (appClass) {
        id shared=((id (*)(id, SEL))objc_msgSend)((id)appClass, NSSelectorFromString(@"sharedApplication"));
        if (shared && [shared respondsToSelector:openSel]) {
            @try {
                if (((BOOL (*)(id, SEL, id))objc_msgSend)(shared, openSel, bundle)) return YES;
            } @catch (id ignored) {}
        }
    }
    return NO;
}

- (void)launchNativeApp:(NSString *)app other:(NSString *)other {
    JBSStatus(@"动作",[NSString stringWithFormat:@"%@ 走系统原生窗格", JBSAppDisplayName(app)]);
    if (![self openAppAnyWay:app]) {
        [self showError:[NSString stringWithFormat:@"%@ 无法启动（四个系统入口都被拒）。可在 Filza 打开 /var/mobile/Library/JiboSplit/trace.log 看具体卡在哪条。", JBSAppDisplayName(app)]];
        return;
    }

    CGRect area=cg(JBSUsableRect(jr(self.window.bounds), [self safe]));
    CGRect target=CGRectZero;
    if (other.length) {
        CGFloat mid=CGRectGetMidY(area);
        target=CGRectMake(area.origin.x, mid+4, area.size.width, CGRectGetMaxY(area)-mid-4);
    } else {
        target=[self fitFloating:self.floatingFrame];
    }
    __weak typeof(self) weak=self;
    // scene 出现的时间不固定，所以要多试几轮；但**成功一次就绝不再下发**。
    // updateSettingsWithBlock: 是对别的应用的 system scene 做跨进程改动，
    // 反复下发会让系统判定为非法 scene 操作，直接把 SpringBoard 带走（注销）。
    // 这是"打开就注销"的真正原因，所以这里加一道一次性闸门。
    // 两条闸门：成功一次就停；即使一直没成功，最多也只碰 2 次。
    // 跨进程改系统 scene 是无保护的高危操作，次数必须硬性封顶。
    __block BOOL frameApplied = NO;
    __block NSInteger attempts = 0;
    NSArray<NSNumber *> *delays=@[@0.45,@0.9,@1.5,@2.4];
    for (NSNumber *delay in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) s=weak; if (!s) return;
            if (frameApplied) return;                 // 已经成功改过一次，不再动它
            id scene=[s findSystemSceneForBundle:app];
            if (!scene) return;                       // 还没起来，不算一次尝试
            if (attempts >= 2) return;                // 已经试满，不再碰系统 scene
            attempts += 1;
            BOOL ok=[s applyFrame:target toScene:scene];
            if (ok) frameApplied = YES;
            JBSTrace([NSString stringWithFormat:@"原生窗格 %@ scene=找到 frame=%@ 结果=%@",
                      app, NSStringFromCGRect(target), ok?@"已下发(仅一次)":@"未成功"]);
        });
    }
    if (other.length) {
        // 另一个应用同时开：两边的进程并行预热，别一个个等。
        self.floatingFrame=CGRectMake(area.origin.x+8, area.origin.y+8,
                                      area.size.width-16,
                                      MAX(180, CGRectGetMidY(area)-area.origin.y-16));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.5*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) s=weak; if (!s) return;
            [s startFirst:other second:nil floating:YES];
        });
    } else {
        // 单应用原生窗格：系统已经在跑它，必须留一个"退出全屏"的入口，
        // 否则用户进去了就出不来（以前这条路根本没有胶囊）。
        self.nativeOnlyBundle=app;
        self.homePill.hidden=NO;
        [self.homePill setTitle:@"退出全屏" forState:UIControlStateNormal];
        [self layoutHomePill];
        [self.window bringSubviewToFront:self.homePill];
    }
}

- (void)startFirst:(NSString *)a second:(NSString *)b floating:(BOOL)floating {
    if (![self optedIn]) return;
    // 微信这类应用不再塞进私有 scene：交给系统正规启动，再借它的窗口视图缩放进来。
    BOOL borrowA=[self isNativeOnlyApp:a];
    BOOL borrowB=(b.length > 0 && [self isNativeOnlyApp:b]);
    if (borrowA && borrowB) {
        [self showError:@"两个应用都记录为需要系统原生窗格，暂时只能同时用一个。请只留其中一个。"];
        return;
    }
    // 命中原生窗格的应用：直接走系统正规启动 + 缩放它自己的窗口，
    // 而不是塞一张占位卡片等用户去点。以前这条路（launchNativeApp）写了却没接线，
    // 所以被标记过的应用永远停在卡片上——这就是"调不出来"。
    if (borrowA || borrowB) {
        NSString *native = borrowA ? a : b;
        NSString *other  = borrowA ? (b.length ? b : nil) : a;
        if (![self stopSession]) {
            [self showError:@"原会话未恢复，禁止启动新会话。请点“重试恢复”，仍失败请关闭目标应用或重启桌面。"];
            return;
        }
        [self launchNativeApp:native other:other];
        return;
    }
    NSArray<NSString *> *knownRisky=JBSRiskyApps();
    BOOL crashedBefore=([knownRisky containsObject:a] || (b.length && [knownRisky containsObject:b]));
    if (crashedBefore && !self.riskConfirmed && !borrowA && !borrowB) {
        NSString *which=[knownRisky containsObject:a] ? a : b;
        __weak typeof(self) weakCrash=self;
        [JBSNotice showIn:self.window
                    title:@"上次就是它把桌面带崩的"
                  message:[NSString stringWithFormat:@"%@ 上次启动时桌面重启了。要么换成别的应用，要么用系统原生方式全屏打开。", JBSAppDisplayName(which)]
                  actions:@[@{@"title":@"换一个应用", @"cancel":@YES, @"handler":^{}},
                            @{@"title":@"仍然再试一次", @"destructive":@YES, @"handler":^{
                                typeof(self) s=weakCrash; if (!s) return;
                                JBSClearRiskyApp(which);
                                s.riskConfirmed=YES;
                                [s startFirst:a second:b floating:floating];
                            }}]];
        return;
    }
    if (!self.riskConfirmed && !borrowA && !borrowB &&
        ([self isRiskyBundle:a] || [self isRiskyBundle:b])) {
        NSString *risky = [self isRiskyBundle:a] ? a : b;
        __weak typeof(self) weakRisk=self;
        [JBSNotice showIn:self.window
                    title:@"这个应用可能让桌面重启"
                  message:(floating
                           ? [NSString stringWithFormat:@"%@ 在私有小窗里可能带崩桌面（表现为直接注销）。要现在试一次吗？", JBSAppDisplayName(risky)]
                           : [NSString stringWithFormat:@"%@ 在私有分屏里可能带崩桌面（表现为直接注销）。建议先单独用悬浮小窗打开它，能出画面再试上下分屏。", JBSAppDisplayName(risky)])
                  actions:@[@{@"title":floating ? @"取消" : @"改用悬浮小窗", @"cancel":@(floating), @"handler":^{
                      typeof(self) s=weakRisk; if (!s) return;
                      if (floating) return;
                      s.riskConfirmed=YES;
                      [s startFirst:risky second:nil floating:YES];
                  }},
                  @{@"title":floating ? @"仍然打开" : @"仍然上下分屏", @"destructive":@YES, @"handler":^{
                      typeof(self) s=weakRisk; if (!s) return;
                      s.riskConfirmed=YES;
                      [s startFirst:a second:b floating:NO];
                  }},
                  @{@"title":@"取消", @"cancel":@YES, @"handler":^{}}]];
        return;
    }
    if (self.crashGuard) { [self confirmCrashRetry:a second:b floating:floating]; return; }
    [self launchFirst:a second:b floating:floating];
}
- (void)confirmCrashRetry:(NSString *)a second:(NSString *)b floating:(BOOL)floating {
    __weak typeof(self) weak=self;
    [JBSNotice showIn:self.window.rootViewController.view
                title:@"上次启动把桌面带崩了"
              message:@"检测到上一个分屏会话没有正常结束（SpringBoard 被重启）。要继续试一次吗？如果再注销，设置页「运行状态」最后一行会停在具体阶段，把那一行发我就能定位。"
              actions:@[
        @{@"title":@"先不试了", @"cancel":@YES, @"handler":^{}},
        @{@"title":@"仍然尝试", @"destructive":@YES, @"handler":^{
            typeof(self) s=weak; if (!s) return;
            s.crashGuard=NO;
            // 用户已经在这里明确同意"仍然尝试"，就不要再被风险名单拦第二次。
            s.riskConfirmed=YES;
            CFPreferencesSetAppValue(CFSTR("CrashGuard"), (__bridge CFPropertyListRef)@NO, CFSTR("com.jiboteng.split"));
            CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
            [s launchFirst:a second:b floating:floating];
        }}]];
}
- (void)launchFirst:(NSString *)a second:(NSString *)b floating:(BOOL)floating {
    if (![self optedIn]) return;
    BOOL single = floating && !b.length;
    if (!a.length || [a isEqualToString:@"com.apple.springboard"] ||
        (!single && (!b.length || [a isEqualToString:b] || [b isEqualToString:@"com.apple.springboard"]))) {
        [self showError:single ? @"需要选择一个非 SpringBoard 的有效应用。"
                              : @"需要两个不同且非 SpringBoard 的有效 Bundle ID。"]; return;
    }
    if (![self stopSession]) {
        [self showError:@"原会话未恢复，禁止启动新会话。请点“重试恢复”，仍失败请关闭目标应用或重启桌面。"];
        return;
    }
    CFPreferencesSetAppValue(CFSTR("SessionActive"), (__bridge CFPropertyListRef)@YES, CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    uint64_t token=JBSSessionBeginStart(&_session);
    if (!token) return;
    JBSStatus(@"动作",single ? [NSString stringWithFormat:@"启动 %@（悬浮小窗）",a]
                             : [NSString stringWithFormat:@"启动 %@ + %@（%@）",a,b,floating?@"悬浮小窗":@"上下分屏"]);
    self.floating=floating;
    // 恢复上次的上下比例（默认对半）。
    id savedRatio=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("SplitRatio"),
                                                                  CFSTR("com.jiboteng.split"));
    if ([savedRatio respondsToSelector:@selector(doubleValue)])
        self.ratio=JBSClamp([savedRatio doubleValue],0.2,0.8);
    // 记住这一对，下次可以从短柄长按菜单一键恢复。
    if (b.length) {
        CFPreferencesSetAppValue(CFSTR("LastFirst"), (__bridge CFStringRef)a, CFSTR("com.jiboteng.split"));
        CFPreferencesSetAppValue(CFSTR("LastSecond"), (__bridge CFStringRef)b, CFSTR("com.jiboteng.split"));
        CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    }
    // 先记账：出画面后清掉；如果桌面重启了，这个标记还在，下次就知道是谁干的。
    JBSSetPendingStart([NSString stringWithFormat:@"%@|%@|%d", a, b ?: @"", floating ? 1 : 0]);
    self.first=[[JBSHostedApp alloc] initWithBundleID:a];
    self.first.borrowed=[self isNativeOnlyApp:a];
    self.second=single ? nil : [[JBSHostedApp alloc] initWithBundleID:b];
    self.second.borrowed=[self isNativeOnlyApp:b];
    __weak typeof(self) weakResume=self;
    if (self.first.borrowed) {
        NSString *target=self.first.bundleID;
        self.first.onResumeTap=^{
            typeof(self) s=weakResume; if (!s) return;
            [s enterNativeApp:target];
        };
    }
    if (self.second.borrowed) {
        NSString *target=self.second.bundleID;
        self.second.onResumeTap=^{
            typeof(self) s=weakResume; if (!s) return;
            [s enterNativeApp:target];
        };
    }
    // 两个托管 scene 给不同层级，避免同层互斥（同层时系统只让最新的那个前台）。
    self.first.sceneLevel=1;
    self.second.sceneLevel=2;
    // 让被系统判成"后台"的托管 scene 也能收到前台更新（否则第二个面板永远黑）。
    JBSSceneGateClear();
    if (!self.first.borrowed) JBSSceneGateTrack(a);
    if (b.length && !self.second.borrowed) JBSSceneGateTrack(b);
    // 先把两个进程都叫醒：它们会并行启动，建 scene 时就不用一个个等冷启动。
    [self startKeyboardWatch];
    [self.first prepareProcess];
    if (self.second) [self.second prepareProcess];
    // 借用模式由系统启动，这里不做"提前拉进程"，否则系统不会为它建正规 scene。
    __weak typeof(self) weak=self;
    JBSHostedApp *first=self.first, *second=self.second;
    [first startWithCompletion:^(NSError *error){
        typeof(self) owner=weak;
        if (!owner || !JBSSessionIsCurrent(&owner->_session,token)) { [first stop]; return; }
        if (error) { [owner closeSession]; [owner showError:error.localizedDescription]; return; }
        if (!second) {
            if (!first.view || ![owner optedIn]) { [owner closeSession]; return; }
            if (!JBSSessionCompleteStart(&owner->_session,token,true)) { [owner closeSession]; return; }
            JBSSetPendingStart(nil);
            [owner buildStage];
            [owner watchForHang:first];
            return;
        }
        [second startWithCompletion:^(NSError *error2){
            typeof(self) controller=weak;
            if (!controller || !JBSSessionIsCurrent(&controller->_session,token)) { [first stop]; [second stop]; return; }
            if (error2 || !first.view || !second.view || ![controller optedIn]) {
                [controller closeSession];
                if (error2) [controller showError:error2.localizedDescription];
                return;
            }
            if (!JBSSessionCompleteStart(&controller->_session,token,true)) { [controller closeSession]; return; }
            JBSSetPendingStart(nil);
            [controller buildStage];
            [controller watchForHang:first];
            [controller watchForHang:second];
        }];
    }];
}
// 角落缩放柄：40pt 的手感区 + 角落里的小三角，贴着窗口边角才拖得动。
- (UIView *)cornerHandle:(NSString *)glyph atRight:(BOOL)right {
    UIView *handle=[[UIView alloc] initWithFrame:CGRectMake(0,0,56,56)];
    handle.backgroundColor=UIColor.clearColor;
    handle.userInteractionEnabled=YES;
    UILabel *mark=[[UILabel alloc] initWithFrame:right?CGRectMake(34,34,22,22):CGRectMake(0,34,22,22)];
    mark.text=glyph;
    mark.font=[UIFont systemFontOfSize:13];
    mark.textColor=[UIColor colorWithWhite:1 alpha:0.55];
    mark.textAlignment=right?NSTextAlignmentRight:NSTextAlignmentLeft;
    mark.userInteractionEnabled=NO;
    [handle addSubview:mark];
    [handle addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(resizeWindow:)]];
    return handle;
}

- (UIButton *)button:(NSString *)text action:(SEL)action {
    UIButton *b=[UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:text forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font=[UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    b.backgroundColor=UIColor.clearColor;   // 底色交给磨砂层
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside]; return b;
}
- (void)buildStage {
    BOOL single=(self.second==nil);
    [self.splitShell removeFromSuperview];
    self.splitShell=nil;
    if (!single) JBSAddQuickPair(self.first.bundleID, self.second.bundleID, self.floating);
    JBSStageView *stage=[[JBSStageView alloc] initWithFrame:self.window.bounds];
    // 悬浮单窗：桌面要透出来，空白区域也不能拦触摸。
    stage.passThrough=single;
    // 舞台本身透明：屏幕最顶部（状态栏那条）完全不画东西，状态栏和通知横幅才不会被挡。
    // 需要黑的区域由两个面板自己承担。
    stage.backgroundColor=UIColor.clearColor;
    self.stage=stage;
    self.paneA=[UIView new];
    self.paneA.backgroundColor=UIColor.blackColor;
    self.paneA.clipsToBounds=YES;
    [self.paneA addSubview:self.first.view];
    [self.stage addSubview:self.paneA];
    UIView *grip=[[UIView alloc] init];
    grip.backgroundColor=[UIColor colorWithWhite:0 alpha:0.02];
    [grip addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragWindow:)]];
    self.grip=grip;
    [self.paneA addSubview:grip];
    if (!single) {
        self.paneB=[UIView new]; self.paneB.backgroundColor=UIColor.blackColor; self.paneB.clipsToBounds=YES;
        [self.paneB addSubview:self.second.view];
        [self.stage addSubview:self.paneB];
    }
    UITapGestureRecognizer *peekTap=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapPeekStrip:)];
    peekTap.cancelsTouchesInView=NO;
    [self.stage addGestureRecognizer:peekTap];
    UITapGestureRecognizer *paneDouble=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(doubleTapPaneTop:)];
    paneDouble.numberOfTapsRequired=2;
    paneDouble.cancelsTouchesInView=NO;
    [self.stage addGestureRecognizer:paneDouble];
    self.divider=[JBSDividerView new];
    self.divider.backgroundColor=[UIColor colorWithRed:0.10 green:0.11 blue:0.13 alpha:1.0];
    self.divider.userInteractionEnabled=YES;
    UIPanGestureRecognizer *divPan=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragDivider:)];
    divPan.maximumNumberOfTouches=1;
    [self.divider addGestureRecognizer:divPan];
    UITapGestureRecognizer *divDouble=[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(resetDivider:)];
    divDouble.numberOfTapsRequired=2;
    [self.divider addGestureRecognizer:divDouble];
    // 中间那颗小抓手，比线亮一点，方便看清位置。
    self.dividerPill=[UIView new];
    self.dividerPill.backgroundColor=[UIColor colorWithWhite:1 alpha:0.30];
    self.dividerPill.layer.cornerRadius=2;
    self.dividerPill.userInteractionEnabled=NO;
    [self.divider addSubview:self.dividerPill];
    [self.stage addSubview:self.divider];
    self.bar=[self button:@"拖动 · 切换模式" action:@selector(toggleMode)];
    self.bar.backgroundColor=UIColor.clearColor;
    self.bar.hidden=YES;   // 顶栏去掉，只保留右上角两个小圆钮
    [self.bar addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragWindow:)]];
    self.closeButton=[self button:@"关闭" action:@selector(closeSession)];
    self.closeButton.backgroundColor=UIColor.clearColor;
    self.killButton=[self button:@"结束" action:@selector(killHostedProcesses)];
    [self.killButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
    self.resizeHandle=[self cornerHandle:@"◢" atRight:YES];
    self.resizeHandleLeft=[self cornerHandle:@"◣" atRight:NO];
    // 原生轻磨砂：一条材质条从屏幕顶一直铺到工具条底部，状态栏和按钮都融在里面。
    self.statusFill=[UIVisualEffectView new];
    ((UIVisualEffectView *)self.statusFill).effect=[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
    self.statusFill.userInteractionEnabled=NO;
    [self.stage addSubview:self.statusFill];
    [self.stage addSubview:self.bar]; [self.stage addSubview:self.closeButton];
    [self.stage addSubview:self.killButton]; [self.stage addSubview:self.resizeHandle];
    [self.stage addSubview:self.resizeHandleLeft];
    self.fullButton=[self button:@"⤢" action:@selector(fullScreenCurrent)];
    [self.fullButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.fullButton.titleLabel.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.fullButton.backgroundColor=[UIColor colorWithWhite:0 alpha:0.55];
    self.fullButton.layer.cornerRadius=11;
    self.fullButton.hidden=YES;
    [self.stage addSubview:self.fullButton];
    self.peekLeftButton=[self button:@"◀" action:@selector(peekLeft)];
    [self.peekLeftButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.peekLeftButton.titleLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    self.peekLeftButton.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
    self.peekLeftButton.layer.cornerRadius=13;
    self.peekLeftButton.hidden=YES;
    [self.stage addSubview:self.peekLeftButton];
    self.peekRightButton=[self button:@"▶" action:@selector(peekRight)];
    [self.peekRightButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.peekRightButton.titleLabel.font=[UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    self.peekRightButton.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
    self.peekRightButton.layer.cornerRadius=13;
    self.peekRightButton.hidden=YES;
    [self.stage addSubview:self.peekRightButton];
    self.orderButton=[self button:@"交换" action:@selector(swapPanes)];
    [self.orderButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.orderButton.titleLabel.font=[UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    self.orderButton.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
    self.orderButton.layer.cornerRadius=13;
    self.orderButton.hidden=YES;
    [self.stage addSubview:self.orderButton];
    self.floatButton=[self button:@"悬浮" action:@selector(toggleMode)];
    [self.floatButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.floatButton.titleLabel.font=[UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
    self.floatButton.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
    self.floatButton.layer.cornerRadius=13;
    self.floatButton.hidden=YES;
    [self.stage addSubview:self.floatButton];
    self.swapButton=[self button:@"搜索" action:@selector(searchToFloat)];
    [self.swapButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    self.swapButton.titleLabel.font=[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    self.swapButton.backgroundColor=[UIColor colorWithWhite:0 alpha:0.55];
    self.swapButton.layer.cornerRadius=11;
    self.swapButton.hidden=YES;
    [self.stage addSubview:self.swapButton];
    // 悬浮窗顶部的细横幅：只有 26pt，App 内容整体下移，不再被按钮压住。
    UIView *banner=[UIView new];
    banner.backgroundColor=[UIColor colorWithWhite:0.05 alpha:1];
    banner.hidden=YES;
    banner.layer.cornerRadius=16;
    banner.layer.cornerCurve=kCACornerCurveContinuous;
    // 横幅挂在 stage 上：它是"窗口外面的那条"，不能进 pane，否则会压住 App 画面。
    [banner addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragWindow:)]];
    // 横幅上的胶囊和贴边钮也吃拖动：不然按住按钮那一下完全拖不动，显得很迟钝。
    for (UIButton *pb in @[self.killButton,self.swapButton,self.fullButton,self.closeButton,
                           self.peekLeftButton,self.peekRightButton]) {
        UIPanGestureRecognizer *pd=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragWindow:)];
        pd.maximumNumberOfTouches=1;
        [pb addGestureRecognizer:pd];
    }
    [self.stage addSubview:banner];
    self.banner=banner;
    CGSize screen=UIScreen.mainScreen.bounds.size;
    double winW=MIN(MAX(screen.width*0.68,220),screen.width-40);
    // 保持屏幕比例，App 排版不会被拉扁或裁切。
    self.floatingFrame=CGRectMake((screen.width-winW)/2,screen.height*0.22,winW,winW*(screen.height/screen.width));
    // 记住上次的位置和尺寸。
    id saved=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("FloatingFrame"), CFSTR("com.jiboteng.split"));
    if ([saved isKindOfClass:NSString.class]) {
        CGRect restored=CGRectFromString(saved);
        if (restored.size.width > 120 && restored.size.height > 120) self.floatingFrame=restored;
    }
    // 贴边收起后的图标标签（点一下还原）。
    self.collapseTag=[self button:@"" action:@selector(expandFloating)];
    self.collapseTag.hidden=YES;
    // 半透明底：底下桌面透出来，像贴了块磨砂玻璃。
    self.collapseTag.backgroundColor=[UIColor colorWithWhite:1 alpha:0.16];
    self.collapseTag.layer.cornerRadius=16;
    self.collapseTag.layer.cornerCurve=kCACornerCurveContinuous;
    self.collapseTag.layer.borderWidth=0.5;
    self.collapseTag.layer.borderColor=[UIColor colorWithWhite:1 alpha:0.30].CGColor;
    self.collapseTag.layer.shadowColor=UIColor.blackColor.CGColor;
    self.collapseTag.layer.shadowOpacity=0.30;
    self.collapseTag.layer.shadowRadius=10;
    self.collapseTag.layer.shadowOffset=CGSizeMake(0,4);
    self.collapseTag.alpha=0.82;
    self.collapseTag.imageView.contentMode=UIViewContentModeScaleAspectFit;
    self.collapseTag.titleLabel.font=[UIFont systemFontOfSize:9];
    self.collapseTag.titleLabel.textAlignment=NSTextAlignmentCenter;
    [self.stage addSubview:self.collapseTag];
    // 底部小白条：上滑退出分屏（热区在 Home 指示条上方，不抢系统手势）。
    self.exitHot=[UIView new];
    self.exitHot.backgroundColor=UIColor.clearColor;
    UIPanGestureRecognizer *exitPan=[[UIPanGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(bottomSwipeExit:)];
    [self.exitHot addGestureRecognizer:exitPan];
    UITapGestureRecognizer *exitTap=[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(exitTapGesture:)];
    [self.exitHot addGestureRecognizer:exitTap];
    [self.stage addSubview:self.exitHot];
    self.exitBar=[UIView new];
    self.exitBar.backgroundColor=[UIColor colorWithWhite:1 alpha:0.34];
    self.exitBar.layer.cornerRadius=2.5;
    self.exitBar.userInteractionEnabled=NO;
    [self.exitHot addSubview:self.exitBar];
    // 文字提示：让人知道这里能上滑/点一下退出，别再靠猜。
    UILabel *exitHint=[UILabel new];
    exitHint.text=@"上滑或点按退出";
    exitHint.font=[UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
    exitHint.textColor=[UIColor colorWithWhite:1 alpha:0.72];
    exitHint.textAlignment=NSTextAlignmentCenter;
    exitHint.backgroundColor=[UIColor colorWithWhite:0 alpha:0.42];
    exitHint.layer.cornerRadius=8;
    exitHint.layer.cornerCurve=kCACornerCurveContinuous;
    exitHint.clipsToBounds=YES;
    exitHint.userInteractionEnabled=NO;
    exitHint.tag=902;
    [self.exitHot addSubview:exitHint];
    self.collapsed=NO;
    self.soloPane=NO;
    self.launcher.hidden=YES;
    // 挂到窗口本体上（不是 rootViewController.view），这样单窗模式把触摸透回桌面时
    // 事件能正常交给下一层窗口。
    [self.window addSubview:self.stage];
    // 空面板：1.2/2.5/4 秒各试一次重挂呈现器（只对还空着的那个动手）。
    __weak typeof(self) weakStage=self;
    for (NSNumber *delay in @[@1.2,@2.5,@4.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) s=weakStage;
            if (!s || !s.stage) return;
            for (JBSHostedApp *hosted in (s.second ? @[s.first,s.second] : @[s.first]))
                [hosted reattachIfEmpty];
        });
    }
    [self installKeyboardRelay];   // 旧版定义了却从没调用：键盘永远弹不出来
    [self watchSystemOverlays];
    [self layoutStage];
    self.homePill.hidden=YES;
    self.window.swipeEnabled=YES;
}
// 短柄长度：滑块改了要能立刻看到，所以每次都从偏好读，不在建窗时定死。
- (CGFloat)shortHandleLength {
    CGFloat len=140;
    id v=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("ShortHandleLength"),
                                                         CFSTR("com.jiboteng.split"));
    if ([v respondsToSelector:@selector(doubleValue)]) len=[v doubleValue];
    return JBSClamp(len,60,220);
}

- (void)layoutEdgeHandle {
    UIView *hot=self.edgeHot;
    if (!hot) return;
    CGSize screen=self.window.bounds.size;
    if (screen.width<40 || screen.height<40) return;
    CGFloat scale=MIN(screen.width,screen.height)/844.0;
    scale=MAX(0.9, MIN(1.25, scale));
    id pref=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("SwipeEdgeRight"),
                                                            CFSTR("com.jiboteng.split"));
    BOOL right = pref ? [pref boolValue] : YES;
    CGFloat len=[self shortHandleLength];
    CGFloat hotW=44*scale, hotH=len*scale;
    CGFloat cy=hot.center.y;
    if (cy<60 || cy>screen.height-60) cy=[self swipeHandleY];
    cy=JBSClamp(cy, 90, screen.height-150);
    hot.frame=CGRectMake(right ? screen.width-hotW : 0, cy-hotH/2, hotW, hotH);
    self.appliedHandleLen=len;
    UIView *handle=self.edgeHandle;
    if (!handle) return;
    CGFloat pw=8*scale;
    CGFloat ph=JBSClamp(len*0.5,44,110)*scale;   // 短柄本体跟着长度一起变，不然只有热区变了看不出来
    handle.frame=CGRectMake(right ? hotW-pw-4 : 4, (hotH-ph)/2, pw, ph);
    UIView *bar=[handle viewWithTag:901];
    if (bar) bar.frame=CGRectMake((pw-3)/2, 9*scale, 3, MAX(8, ph-18*scale));
}

- (CGFloat)swipeHandleY {
    CGFloat h=self.window.bounds.size.height;
    id saved=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("SwipeEdgeY"),
                                                             CFSTR("com.jiboteng.split"));
    if ([saved isKindOfClass:NSNumber.class]) {
        CGFloat y=[saved doubleValue];
        if (y>60 && y<h-60) return y;
    }
    return h*0.46;
}

- (void)rememberSwipeHandleY:(CGFloat)y {
    CFPreferencesSetAppValue(CFSTR("SwipeEdgeY"), (__bridge CFPropertyListRef)@(y), CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
}

// 长按短柄：有上次分屏记录就给菜单（继续上次 / 换边），没有就直接换边。
- (void)toggleEdgeSide:(UILongPressGestureRecognizer *)g {
    if (g.state!=UIGestureRecognizerStateBegan) return;
    self.edgeDidLongPress=YES;
    __weak typeof(self) weakEdge=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.9*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        typeof(self) se=weakEdge; if (se) se.edgeDidLongPress=NO;
    });
    NSString *lastA=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("LastFirst"),
                                                                    CFSTR("com.jiboteng.split"));
    NSString *lastB=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("LastSecond"),
                                                                    CFSTR("com.jiboteng.split"));
    BOOL hasPair=([lastA isKindOfClass:NSString.class] && lastA.length &&
                  [lastB isKindOfClass:NSString.class] && lastB.length);
    if (!hasPair || self.stage) { [self flipEdgeSide]; return; }
    UIImpactFeedbackGenerator *fb=[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [fb impactOccurred];
    __weak typeof(self) weakSelf=self;
    UIView *host=self.window.rootViewController.view ?: self.window;
    [JBSNotice showIn:host
                title:@"短柄"
              message:[NSString stringWithFormat:@"上次分屏：%@  ⇅  %@",
                       JBSAppDisplayName(lastA), JBSAppDisplayName(lastB)]
              actions:@[@{@"title":@"继续上次分屏",@"handler":^{
                            typeof(self) s2=weakSelf; if (!s2) return;
                            [s2 startFirst:lastA second:lastB floating:NO];
                        }},
                        @{@"title":@"换到另一边",@"handler":^{
                            typeof(self) s2=weakSelf; if (!s2) return;
                            [s2 flipEdgeSide];
                        }},
                        @{@"title":@"取消",@"cancel":@YES}]];
}

// 短柄左右换边，立刻生效并记住。
- (void)flipEdgeSide {
    id pref=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("SwipeEdgeRight"),
                                                            CFSTR("com.jiboteng.split"));
    BOOL wasRight = pref ? [pref boolValue] : YES;
    BOOL nowRight = !wasRight;
    CFPreferencesSetAppValue(CFSTR("SwipeEdgeRight"), (__bridge CFPropertyListRef)@(nowRight),
                             CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    [self placeEdgeHandleRight:nowRight];
    UIImpactFeedbackGenerator *fb=[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [fb impactOccurred];
    JBSStatus(@"手势",nowRight ? @"短柄已换到右边缘" : @"短柄已换到左边缘");
}

- (void)placeEdgeHandleRight:(BOOL)right {
    UIView *hot=self.edgeHot;
    if (!hot) return;
    CGSize screen=self.window.bounds.size;
    CGFloat hotW=hot.bounds.size.width, hotH=hot.bounds.size.height;
    CGFloat cy=hot.center.y;
    hot.frame=CGRectMake(right ? screen.width-hotW : 0, cy-hotH/2, hotW, hotH);
    UIView *handle=self.edgeHandle;
    if (handle) {
        CGFloat pw=handle.bounds.size.width, ph=handle.bounds.size.height;
        handle.frame=CGRectMake(right ? hotW-pw-4 : 4, (hotH-ph)/2, pw, ph);
    }
    (void)screen;
}

// 轻点短柄：直接呼出面板。
- (void)edgePan:(UIPanGestureRecognizer *)g {
    UIView *hot=g.view;
    CGPoint t=[g translationInView:self.window];
    id pref=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("SwipeEdgeRight"),
                                                            CFSTR("com.jiboteng.split"));
    BOOL rightEdge = pref ? [pref boolValue] : YES;
    if (g.state==UIGestureRecognizerStateBegan) {
        self.edgeStartY=hot.center.y;
        self.edgeDidLongPress=NO;
        return;
    }
    if (g.state==UIGestureRecognizerStateChanged) {
        // 上下拖只调短柄高度：只在命中区内识别，不会被当成呼出。
        if (fabs(t.y) > fabs(t.x) && fabs(t.y) > 6) {
            CGFloat h=self.window.bounds.size.height;
            CGFloat ny=JBSClamp(self.edgeStartY+t.y, 90, h-150);
            hot.center=CGPointMake(hot.center.x, ny);
        }
        return;
    }
    if (g.state!=UIGestureRecognizerStateEnded) return;
    [self rememberSwipeHandleY:hot.center.y];
    if (self.edgeDidLongPress) { self.edgeDidLongPress=NO; return; }   // 刚换过边，不要再呼出
    if (!CFPreferencesGetAppBooleanValue(CFSTR("CornerSwipe"),CFSTR("com.jiboteng.split"),NULL)) return;
    // 几乎没位移 = 轻点一下，直接呼出面板。
    if (fabs(t.x) < 8 && fabs(t.y) < 8) {
        UIImpactFeedbackGenerator *fbTap=[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [fbTap impactOccurred];
        [self showMenu];
        return;
    }
    if (!(fabs(t.x) > fabs(t.y))) return;
    BOOL inward = rightEdge ? (t.x < -24) : (t.x > 24);
    if (!inward) return;
    JBSStatus(@"动作",rightEdge ? @"右边缘向内轻扫呼出" : @"左边缘向内轻扫呼出");
    UIImpactFeedbackGenerator *fb=[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];
    [self showMenu];
}

// 轻点小白条同样退出分屏。
- (void)exitTapGesture:(UITapGestureRecognizer *)g {
    if (g.state!=UIGestureRecognizerStateEnded) return;
    if (self.exitHot.hidden) return;
    [self exitImmediately];
}

// 底部小白条上滑：退出分屏（回桌面，应用恢复原状）。
// 上滑只要越过一小段就直接退：等手指抬起容易被系统手势抢走，表现就是卡住不动。
- (void)bottomSwipeExit:(UIPanGestureRecognizer *)g {
    if (g.state==UIGestureRecognizerStateBegan) {
        self.swipeExitFired=NO;
        JBSTrace(@"上滑判定：白条热区开始拖动");
        return;
    }
    CGPoint t=[g translationInView:self.stage];
    if (g.state!=UIGestureRecognizerStateChanged && g.state!=UIGestureRecognizerStateEnded) return;
    if (self.swipeExitFired) return;
    // 上滑一点点就退；横向为主的拖动不算，别把横向滑动误判成退出。
    if (t.y > -6) return;
    if (fabs(t.x) > fabs(t.y) * 1.6) return;
    self.swipeExitFired=YES;
    [self exitImmediately];
}

/* 上滑退出挂在窗口上：pane 里的宿主 App 视图会把触摸吃掉，
 * 挂在自己 stage 的热区上时经常收不到，结果是系统 Home 手势接管、两个面板一起黑掉还退不出去。
 * 窗口是所有这些视图的祖先，手势永远能收到；同时允许与系统/子视图手势并行，只做"顺便判定上滑"。 */
- (void)installBottomSwipeExit {
    if (!self.window) return;
    if (!self.swipeUpExit) {
        UIPanGestureRecognizer *g=[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(swipeUpFromBottom:)];
        g.delegate=self;
        g.cancelsTouchesInView=NO;
        g.delaysTouchesBegan=NO;
        g.delaysTouchesEnded=NO;
        self.swipeUpExit=g;
        [self.window addGestureRecognizer:g];
    }
    self.swipeUpExit.enabled=YES;
}

// 只认从屏幕最底部那一段开始的上滑，App 正文里往下翻列表不受影响。
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if (g!=self.swipeUpExit) return YES;
    if (!self.stage || self.stage.hidden || self.floating) return NO;
    if (!CFPreferencesGetAppBooleanValue(CFSTR("BottomSwipeExit"),CFSTR("com.jiboteng.split"),NULL)) return NO;
    CGFloat y=[touch locationInView:self.stage].y;
    return y > CGRectGetHeight(self.stage.bounds)-130;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
- (void)swipeUpFromBottom:(UIPanGestureRecognizer *)g {
    if (g.state==UIGestureRecognizerStateBegan) { self.swipeExitFired=NO; return; }
    if (g.state!=UIGestureRecognizerStateChanged && g.state!=UIGestureRecognizerStateEnded) return;
    if (self.swipeExitFired) return;
    if ([g translationInView:self.stage].y > -6) return;
    self.swipeExitFired=YES;
    [self exitImmediately];
}

// 窗口层收到"从底部往上滑"，不管系统手势抢没抢，都退。
- (void)overlaySwipeUpExit {
    if (!self.stage || self.stage.hidden) return;
    if (self.floating || self.collapsed) return;
    if (!CFPreferencesGetAppBooleanValue(CFSTR("BottomSwipeExit"),CFSTR("com.jiboteng.split"),NULL)) return;
    if (self.swipeExitFired) return;
    self.swipeExitFired=YES;
    JBSTrace(@"上滑判定：走窗口兜底退出");
    [self exitImmediately];
}

// 先把界面收掉（视觉上立刻回到桌面），再在下一帧销毁 scene，避免看起来卡住。
- (void)exitImmediately {
    JBSTrace(@"上滑判定：执行退出");
    self.homePill.hidden=YES;
    self.window.swipeEnabled=YES;
    if (!self.stage) return;
    JBSStatus(@"动作",@"底部上滑退出分屏");
    UIImpactFeedbackGenerator *fb=[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];
    self.swipeUpExit.enabled=NO;
    self.exitHot.hidden=YES;
    self.stage.hidden=YES;
    self.launcher.hidden=NO;
    __weak typeof(self) weak=self;
    dispatch_async(dispatch_get_main_queue(), ^{
        typeof(self) s=weak; if (!s) return;
        [s closeSession];
    });
}

// 悬浮窗中间那个搜索钮：换一个小窗里的应用，模式不变。
- (void)swapFloatingApp {
    if (!self.floating || !self.first) return;
    JBSStatus(@"动作",@"换悬浮窗应用");
    [self showMenu];
}

- (void)noop {}

/* 第二个应用启动时，系统会把第一个应用推到后台（面板变黑）。
 * 这里错开几个时间点把它重新推回前台：只推几次，不长期和系统抢。 */
- (void)kickUnreadyScenes {
    __weak typeof(self) weak=self;
    for (NSNumber *delay in @[@1.5,@3.0,@5.0,@8.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(delay.doubleValue*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
            typeof(self) s=weak;
            if (!s || !s.stage) return;
            for (JBSHostedApp *hosted in (s.second ? @[s.first,s.second] : @[s.first])) {
                [hosted reassertForeground];
            }
        });
    }
}
- (JBSInsets)safe {
    UIEdgeInsets i=self.window.safeAreaInsets;
    if (i.top < 20) {
        // 我们自己建的 overlay 窗口不是 App 窗口，safeAreaInsets 常常是 0，
        // 结果顶栏压到状态栏上、还把下拉控制中心的手势区盖住。退到桌面窗口/状态栏高度。
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (w == self.window || w.isHidden) continue;
            UIEdgeInsets other = w.safeAreaInsets;
            if (other.top > i.top) { i = other; break; }
        }
        if (i.top < 20) {
            CGFloat bar = UIApplication.sharedApplication.statusBarFrame.size.height;
            i.top = bar >= 20 ? bar : 54;
        }
        if (i.bottom < 20) i.bottom = 34;
    }
    return (JBSInsets){i.top,i.left,i.bottom,i.right};
}

// 控制中心/通知中心弹出来时把我们这一层收起来，否则它会盖在系统 UI 上面。
- (void)watchSystemOverlays {
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSString *name in @[@"SBControlCenterControllerWillPresentNotification",
                             @"SBControlCenterPresentationDidBeginNotification",
                             @"SBCoverSheetWillPresentNotification"]) {
        [center addObserver:self selector:@selector(systemOverlayWillShow:) name:name object:nil];
    }
    for (NSString *name in @[@"SBControlCenterControllerDidDismissNotification",
                             @"SBControlCenterPresentationDidEndNotification",
                             @"SBCoverSheetDidDismissNotification"]) {
        [center addObserver:self selector:@selector(systemOverlayDidHide:) name:name object:nil];
    }
}
- (void)systemOverlayWillShow:(NSNotification *)note { self.stage.hidden = YES; }
- (void)systemOverlayDidHide:(NSNotification *)note { self.stage.hidden = NO; }
// 把 App 图标重绘到指定边长：按钮不会自动缩放 imageView，原图直接塞会溢出。
static UIImage *JBSIconAtSize(UIImage *img, CGFloat side) {
    if (!img || side < 1) return img;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(side, side), NO, 0);
    [img drawInRect:CGRectMake(0, 0, side, side)];
    UIImage *out = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return out ?: img;
}

// 系统键盘是 SpringBoard 自己的窗口，我们的私有场景收不到键盘通知，只能从窗口层级上看。
- (CGFloat)keyboardOverlap {
    CGFloat overlap=0;
    CGFloat screenH=self.window.bounds.size.height;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (w==self.window || w.hidden || w.alpha<0.02) continue;
        NSString *cls=NSStringFromClass(w.class);
        if (![cls containsString:@"Keyboard"] && ![cls containsString:@"InputSet"]) continue;
        CGFloat o=CGRectGetMaxY(self.window.bounds)-CGRectGetMinY(w.frame);
        if (o>60 && o<screenH*0.62) overlap=MAX(overlap,o);
    }
    return overlap;
}

// 分屏/小窗统一的圆角半径，设置页可调（8–26，默认 20）。
- (CGFloat)splitCornerRadius {
    CGFloat r = 20;
    id v = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("CornerRadius"),
                                                            CFSTR("com.jiboteng.split"));
    if ([v respondsToSelector:@selector(doubleValue)]) r = [v doubleValue];
    return JBSClamp(r, 8, 26);
}

- (void)ensureParent:(UIView *)child under:(UIView *)parent {
    if (!child || !parent) return;
    if (child.superview == parent) return;
    [parent addSubview:child];
}

- (void)layoutStage {
    if (!self.stage) return;
    self.splitShell.hidden=YES;
    self.orderButton.hidden=YES; self.floatButton.hidden=YES;
    // 离开上下分屏时把子视图搬回舞台：容器只是分屏模式的外壳。
    if (self.floating || self.soloPane) {
        [self ensureParent:self.banner under:self.stage];
        [self ensureParent:self.paneA under:self.stage];
        [self ensureParent:self.divider under:self.stage];
        if (self.paneB) [self ensureParent:self.paneB under:self.stage];
        [self ensureParent:self.splitShell under:self.stage];
    }
    JBSRect bounds=jr(self.stage.bounds); JBSInsets safe=[self safe];
    // 面板要铺到屏幕最底：只让内容避开 Home 指示条，不留桌面空白。
    JBSInsets flush=safe; flush.bottom=0;
    JBSRect usable=JBSUsableRect(bounds,flush);
    double toolbar=fmin(6,usable.h);      // 只留 6pt 呼吸位，不再占一整条顶栏
    self.statusFill.hidden=YES;           // 磨砂长条也不要了
    self.bar.hidden=YES;
    // 磨砂条只做材质，不拦触摸：下拉控制中心要能从这里开始。
    self.statusFill.userInteractionEnabled=NO;
    ((JBSStageView *)self.stage).topPassHeight=usable.y;
    self.fullButton.hidden=YES;
    CGFloat killW=fmin(64,usable.w);
    CGFloat closeW=fmin(72,usable.w);
    self.bar.frame=CGRectMake(usable.x,usable.y,MAX(0,usable.w-killW-closeW),toolbar);
    self.killButton.frame=CGRectMake(usable.x+MAX(0,usable.w-killW-closeW),usable.y,killW,toolbar);
    self.closeButton.frame=CGRectMake(usable.x+MAX(0,usable.w-closeW),usable.y,closeW,toolbar);
    safe.top+=toolbar;
    safe.bottom=0;   // 分屏区域一直铺到屏幕最底，Home 指示条压在内容上也不留空白
    if (self.soloPane && self.first) {
        // 拖到最上/最下退出了一侧：剩下这个直接铺满可用区，没有分隔条。
        JBSInsets soloFlush=flush; soloFlush.top+=28;   // 顶部给按钮留一条，别压住 App 的顶栏
        self.paneA.frame=cg(JBSUsableRect(bounds,soloFlush));
        self.paneA.layer.cornerRadius=0; self.paneA.layer.shadowOpacity=0;
        self.paneA.layer.maskedCorners=kCALayerMinXMinYCorner|kCALayerMaxXMinYCorner|kCALayerMinXMaxYCorner|kCALayerMaxXMaxYCorner;
        self.paneA.layer.borderWidth=0; self.paneA.hidden=self.collapsed;
        if (self.paneB) self.paneB.hidden=YES;
        self.divider.hidden=YES; self.resizeHandle.hidden=YES; self.resizeHandleLeft.hidden=YES;
        self.banner.hidden=YES; self.swapButton.hidden=YES;
        self.grip.hidden=YES; self.bar.hidden=YES;
        self.closeButton.hidden=self.collapsed; self.killButton.hidden=self.collapsed;
        self.fullButton.hidden=self.collapsed;
        // 三个中文胶囊，右对齐、彼此留 8pt。
        CGFloat sw=46, sh=26, sgap=8, sy=usable.y+5;
        CGFloat sx=usable.x+usable.w-(sw*3+sgap*2)-6;
        NSArray<UIButton *> *soloButtons=@[self.killButton,self.fullButton,self.closeButton];
        for (NSUInteger i=0;i<soloButtons.count;i++) {
            UIButton *b=soloButtons[i];
            b.frame=CGRectMake(sx+i*(sw+sgap), sy, sw, sh);
            b.layer.cornerRadius=sh/2;
            b.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
            b.titleLabel.font=[UIFont systemFontOfSize:10.5 weight:UIFontWeightMedium];
            [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            [self.stage bringSubviewToFront:b];
        }
        [self.killButton setTitle:@"结束" forState:UIControlStateNormal];
        [self.killButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
        [self.fullButton setTitle:@"全屏" forState:UIControlStateNormal];
        [self.closeButton setTitle:@"关闭" forState:UIControlStateNormal];
    } else if (self.floating && !self.second) {
        // 单应用悬浮：窗口按屏幕比例自适应，按住顶部条即可拖动，右下角缩放。
        self.floatingFrame=[self fitFloating:self.floatingFrame];
        if (self.keyboardInset>0) {
            CGRect ff=self.floatingFrame;
            CGFloat kbTop=self.stage.bounds.size.height-self.keyboardInset;
            if (CGRectGetMaxY(ff) > kbTop) ff.origin.y=MAX(usable.y, kbTop-ff.size.height);
            self.floatingFrame=ff;
        }
        self.paneA.frame=self.floatingFrame;
        self.paneA.layer.cornerRadius=[self splitCornerRadius];
        self.paneA.layer.cornerCurve=kCACornerCurveContinuous;
        self.paneA.layer.borderWidth=0;
        self.paneA.layer.shadowColor=UIColor.blackColor.CGColor;
        self.paneA.layer.shadowOpacity=0.32;
        self.paneA.layer.shadowRadius=22;
        self.paneA.layer.shadowOffset=CGSizeMake(0,10);
        self.paneA.clipsToBounds=YES;
        self.divider.hidden=YES;
        self.resizeHandle.hidden=NO; self.resizeHandleLeft.hidden=NO;
        CGRect f=self.floatingFrame;
        // 缩放柄贴死在两个下角，触摸区 56pt。
        self.resizeHandle.frame=CGRectMake(CGRectGetMaxX(f)-56,CGRectGetMaxY(f)-56,56,56);
        self.resizeHandleLeft.frame=CGRectMake(CGRectGetMinX(f),CGRectGetMaxY(f)-56,56,56);
        [self.stage bringSubviewToFront:self.resizeHandle];
        [self.stage bringSubviewToFront:self.resizeHandleLeft];
        // 窗内不放任何按钮：拖动条收起来，App 画面完整铺满。
        self.grip.hidden=YES;
        self.paneA.hidden=self.collapsed;
        self.bar.hidden=YES;
        // 窗口上方独立一条横幅（在窗外），三个钮装在横幅里，压不到 App 自己的顶栏。
        CGFloat bh=30, bgap=0;
        CGFloat by=CGRectGetMinY(f)-bh-bgap;
        if (by < usable.y) {
            // 上面没地方了：整扇窗往下让，横幅始终待在屏幕和安全区里。
            CGFloat dy=usable.y-by;
            f.origin.y+=dy;
            CGFloat maxH=(usable.y+usable.h)-f.origin.y;
            if (maxH > 200 && f.size.height > maxH) f.size.height=maxH;
            self.paneA.frame=f;
            self.resizeHandle.frame=CGRectMake(CGRectGetMaxX(f)-56,CGRectGetMaxY(f)-56,56,56);
            self.resizeHandleLeft.frame=CGRectMake(CGRectGetMinX(f),CGRectGetMaxY(f)-56,56,56);
            by=CGRectGetMinY(f)-bh-bgap;
        }
        self.banner.hidden=self.collapsed;
        self.banner.frame=CGRectMake(CGRectGetMinX(f), by, f.size.width, bh);
        // 横幅和窗口拼成一条：横幅只圆上两角，窗口只圆下两角，中间严丝合缝。
        self.banner.layer.cornerRadius=15;
        self.banner.layer.maskedCorners=kCALayerMinXMinYCorner|kCALayerMaxXMinYCorner;
        self.paneA.layer.maskedCorners=kCALayerMinXMaxYCorner|kCALayerMaxXMaxYCorner;
        self.paneA.layer.cornerRadius=19;
        [self.stage bringSubviewToFront:self.banner];
        // 横幅左右两端各一颗贴边钮，中间四颗中文胶囊。窗口窄的时候整体缩，不能互相压。
        CGFloat bh2=MIN(20, bh-8);
        CGFloat bcy=by+(bh-bh2)/2;
        CGFloat sideW=MIN(24, MAX(20, bh2)), sidePad=(f.size.width>240 ? 6 : 4);
        BOOL roomy=(f.size.width>=250);      // 太窄就把两端贴边钮收起来，先保住中间三颗
        self.peekLeftButton.hidden=(self.collapsed || !roomy);
        self.peekRightButton.hidden=(self.collapsed || !roomy);
        self.peekLeftButton.frame=CGRectMake(CGRectGetMinX(f)+sidePad, bcy, sideW, bh2);
        self.peekLeftButton.layer.cornerRadius=bh2/2;
        self.peekRightButton.frame=CGRectMake(CGRectGetMaxX(f)-sidePad-sideW, bcy, sideW, bh2);
        self.peekRightButton.layer.cornerRadius=bh2/2;
        [self.stage bringSubviewToFront:self.peekLeftButton];
        [self.stage bringSubviewToFront:self.peekRightButton];
        CGFloat innerW=roomy ? f.size.width-2*(sidePad*2+sideW) : f.size.width-2*8;
        CGFloat bgap2=(innerW>190 ? 8 : 5);
        CGFloat bs=MIN(46, MAX(30, (innerW-bgap2*3)/4.0));   // 四颗：搜索 / 全屏 / 结束 / 关闭
        CGFloat total=bs*4+bgap2*3;
        CGFloat maxTotal=f.size.width-16;                    // 绝不允许超出横幅，避免压到两端
        if (total > maxTotal) { bs=MAX(22,(maxTotal-bgap2*3)/4.0); total=bs*4+bgap2*3; }
        CGFloat bx=CGRectGetMinX(f)+(f.size.width-total)/2.0;
        NSArray<UIButton *> *bannerButtons=@[self.swapButton,self.fullButton,self.killButton,self.closeButton];
        for (NSUInteger i=0;i<bannerButtons.count;i++) {
            UIButton *b=bannerButtons[i];
            b.frame=CGRectMake(bx+i*(bs+bgap2), bcy, bs, bh2);
            b.layer.cornerRadius=bh2/2;
            b.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
            b.titleLabel.font=[UIFont systemFontOfSize:(bs<40?9:10) weight:UIFontWeightMedium];
            b.hidden=self.collapsed;
            [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            // 横幅是不透明的黑条，四颗必须逐个提到横幅之上，漏一颗就会被整条盖掉。
            [self.stage bringSubviewToFront:b];
        }
        [self.closeButton setTitle:@"关闭" forState:UIControlStateNormal];
        [self.closeButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [self.killButton setTitle:@"结束" forState:UIControlStateNormal];
        [self.killButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
        self.killButton.hidden=self.collapsed;
        [self.swapButton setTitle:@"搜索" forState:UIControlStateNormal];
        [self.swapButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        self.swapButton.hidden=self.collapsed;
        [self.fullButton setTitle:@"全屏" forState:UIControlStateNormal];
        [self.fullButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        self.fullButton.hidden=self.collapsed;
        [self.stage bringSubviewToFront:self.killButton];
        self.bar.enabled=NO;
    } else if (self.floating) {
        self.paneA.frame=cg(JBSUsableRect(bounds,flush));
        self.floatingFrame=[self fitFloating:self.floatingFrame];
        if (self.paneB) self.paneB.frame=self.floatingFrame;
        self.paneB.layer.cornerRadius=14;
        self.divider.hidden=YES; self.resizeHandle.hidden=NO; self.resizeHandleLeft.hidden=NO;
        self.banner.hidden=YES; self.swapButton.hidden=YES;
        CGRect f=self.floatingFrame;
        self.resizeHandle.frame=CGRectMake(CGRectGetMaxX(f)-56,CGRectGetMaxY(f)-56,56,56);
        self.resizeHandleLeft.frame=CGRectMake(CGRectGetMinX(f),CGRectGetMaxY(f)-56,56,56);
        [self.stage bringSubviewToFront:self.resizeHandle];
        [self.stage bringSubviewToFront:self.resizeHandleLeft];
        self.grip.hidden=YES;
        self.closeButton.frame=CGRectMake(usable.x+usable.w-34, usable.y+6, 28, 28);
        self.closeButton.layer.cornerRadius=14;
        self.closeButton.backgroundColor=[UIColor colorWithWhite:0 alpha:0.45];
        [self.closeButton setTitle:@"✕" forState:UIControlStateNormal];
        // 「结束」贴在 ✕ 左边：关闭只收窗口，要彻底停才按它。
        self.killButton.frame=CGRectMake(usable.x+usable.w-34-36, usable.y+6, 32, 28);
        self.killButton.layer.cornerRadius=14;
        self.killButton.backgroundColor=[UIColor colorWithWhite:0 alpha:0.45];
        self.killButton.titleLabel.font=[UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
        [self.killButton setTitle:@"结束" forState:UIControlStateNormal];
        [self.killButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
        self.killButton.hidden=self.collapsed;
    } else {
        // 分屏：横幅和两块面板装进同一个圆角容器，轮廓完全一致，不会有缺角漏白。
        // 竖屏上下分，横屏自动改成左右分 —— 横屏高度不够，上下分每块只剩一百多点。
        BOOL landscape=(bounds.w > bounds.h);
        CGFloat barH=landscape ? 28 : 32;
        JBSInsets splitSafe=safe; splitSafe.top+=barH;
        JBSLayout layout=JBSSplitLayout(bounds,splitSafe,self.ratio,10);

        JBSInsets immersive=safe; immersive.top-=toolbar;   // 顶栏上提，贴着状态栏底沿，不留桌面缝
        JBSRect whole=JBSUsableRect(bounds,immersive);
        // 键盘顶上来时整块上收，别让输入框被盖住。
        CGFloat kbOverlap=[self keyboardOverlap];
        if (kbOverlap>0) whole.h=MAX(180, whole.h-kbOverlap);
        CGFloat shellR=[self splitCornerRadius];
        UIView *shell=self.splitShell;
        if (!shell) {
            shell=[UIView new];
            shell.backgroundColor=[UIColor colorWithWhite:0.05 alpha:1];
            shell.layer.cornerCurve=kCACornerCurveContinuous;
            shell.clipsToBounds=YES;
            self.splitShell=shell;
            [self.stage addSubview:shell];
        }
        shell.hidden=NO;
        shell.frame=cg(whole);
        shell.layer.cornerRadius=shellR;

        // 四个子视图统一挪进容器，坐标改成相对容器的。
        [self ensureParent:self.banner under:shell];
        [self ensureParent:self.paneA under:shell];
        [self ensureParent:self.divider under:shell];
        if (self.paneB) [self ensureParent:self.paneB under:shell];

        CGFloat shellW=whole.w, shellY=whole.y;
        CGFloat innerH=MAX(80, whole.h-barH);
        CGRect fa, fb, dv;
        if (landscape) {
            CGFloat dw=10;
            CGFloat w1=(shellW-dw)*JBSClamp(self.ratio,0.2,0.8);
            fa=CGRectMake(0,barH,w1,innerH);
            dv=CGRectMake(w1,barH,dw,innerH);
            fb=CGRectMake(w1+dw,barH,MAX(1,shellW-w1-dw),innerH);
        } else {
            CGFloat firstH=layout.first.h, divH=layout.divider.h;
            fa=CGRectMake(0,barH,shellW,firstH);
            dv=CGRectMake(0,barH+firstH,shellW,divH);
            fb=CGRectMake(0,barH+firstH+divH,shellW,MAX(1,innerH-firstH-divH));
        }

        self.banner.hidden=self.collapsed;
        self.banner.frame=CGRectMake(0, 0, shellW, barH);
        self.banner.layer.cornerRadius=0;          // 圆角交给容器
        self.banner.layer.maskedCorners=kCALayerMinXMinYCorner|kCALayerMaxXMinYCorner|
                                       kCALayerMinXMaxYCorner|kCALayerMaxXMaxYCorner;

        // 上块 / 左块：四角全直，紧贴横幅和分隔条。
        self.paneA.frame=fa;
        self.paneA.layer.cornerRadius=0;
        self.paneA.layer.maskedCorners=kCALayerMinXMinYCorner|kCALayerMaxXMinYCorner|
                                      kCALayerMinXMaxYCorner|kCALayerMaxXMaxYCorner;
        self.paneA.hidden=self.collapsed;

        // 分隔条：直角，两侧不留缝；横屏时竖着放。
        self.divider.frame=dv;
        self.divider.hidden=NO;
        self.divider.layer.cornerRadius=0;
        if (self.dividerPill) {
            if (landscape) self.dividerPill.frame=CGRectMake((dv.size.width-4)/2,(dv.size.height-40)/2,4,40);
            else self.dividerPill.frame=CGRectMake((dv.size.width-40)/2,(dv.size.height-4)/2,40,4);
            id hidePill=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("DividerHidePill"),
                                                                        CFSTR("com.jiboteng.split"));
            self.dividerPill.hidden=(hidePill && [hidePill boolValue]);
            [self.divider bringSubviewToFront:self.dividerPill];
        }
        [shell bringSubviewToFront:self.divider];

        // 下块 / 右块：直角，轮廓由容器负责。
        if (self.paneB) {
            self.paneB.frame=fb;
            self.paneB.layer.cornerRadius=0;
            self.paneB.layer.maskedCorners=kCALayerMinXMinYCorner|kCALayerMaxXMinYCorner|
                                          kCALayerMinXMaxYCorner|kCALayerMaxXMaxYCorner;
            self.paneB.hidden=NO;
        }

        self.resizeHandle.hidden=YES; self.resizeHandleLeft.hidden=YES;
        self.grip.hidden=YES;

        // 五个胶囊贴在横幅里，绝对坐标 = 容器原点 + 相对位置。
        // 分屏顶栏五颗：交换 / 悬浮 / 全屏 / 结束 / 关闭。搜索只留小窗那一套。
        CGFloat bmargin=12;
        CGFloat availW=shellW-bmargin*2;
        CGFloat bsz=MIN(52,(availW-4*8)/5.0);
        CGFloat bh2=MIN(20,barH-8);
        CGFloat bgap2=(availW-bsz*5)/4.0;   // 剩下的宽度全分给间距，五颗自然散开
        CGFloat bx=whole.x+bmargin;
        CGFloat bcy=shellY+(barH-bh2)/2;
        NSArray<UIButton *> *btns=@[self.orderButton,self.floatButton,self.fullButton,self.killButton,self.closeButton];
        for (NSUInteger i=0;i<btns.count;i++) {
            UIButton *b=btns[i];
            b.frame=CGRectMake(bx+i*(bsz+bgap2), bcy, bsz, bh2);
            b.layer.cornerRadius=bh2/2;
            b.backgroundColor=[UIColor colorWithWhite:1 alpha:0.13];
            b.titleLabel.font=[UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
            b.hidden=self.collapsed;
            [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            [self.stage bringSubviewToFront:b];
        }
        [self.orderButton setTitle:@"交换" forState:UIControlStateNormal];
        [self.orderButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [self.floatButton setTitle:@"悬浮" forState:UIControlStateNormal];
        [self.floatButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [self.fullButton setTitle:@"全屏" forState:UIControlStateNormal];
        [self.fullButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        [self.closeButton setTitle:@"关闭" forState:UIControlStateNormal];
        [self.closeButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        // 分屏顶栏不放开搜索；「结束」五颗里已经有，随时能收进程。
        self.swapButton.hidden=YES;
        [self.killButton setTitle:@"结束" forState:UIControlStateNormal];
        [self.killButton setTitleColor:UIColor.systemRedColor forState:UIControlStateNormal];
        self.killButton.hidden=self.collapsed;
    }
    // 底部小白条只在分屏/单侧铺满时出现，悬浮小窗时让开桌面。
    BOOL swipeExit=CFPreferencesGetAppBooleanValue(CFSTR("BottomSwipeExit"),CFSTR("com.jiboteng.split"),NULL);
    BOOL showExitBar = swipeExit && !self.floating && (self.second!=nil || self.soloPane);
    self.exitHot.hidden = !showExitBar;
    self.window.jbsExitWanted = showExitBar;
    if (showExitBar) {
        // 热区抬到系统 Home 手势之上，避免手势被系统抢走。
        CGFloat hotW=fmin(320,usable.w);
        // 只占最底下一小条，系统 Home 手势仍然优先，避免"上滑没反应又退不出去"。
        // 系统 Home 手势占着最底下 ~34pt，白条压在那里手指一放就被系统接管。
        // 整条热区抬到离底 40–104pt，既不碰 Home 手势区，也在大拇指够得到的位置。
        self.exitHot.frame=CGRectMake(usable.x, bounds.h-104, usable.w, 64);
        self.exitBar.frame=CGRectMake((hotW-140)/2, 64-22, 140, 5);
        UIView *hint=[self.exitHot viewWithTag:902];
        hint.frame=CGRectMake((usable.w-92)/2, 64-54, 92, 17);
        [self.stage bringSubviewToFront:self.exitHot];
    }
    if ([self.stage isKindOfClass:JBSStageView.class] && self.edgeHot) {
        ((JBSStageView *)self.stage).yieldRect =
            [self.stage convertRect:self.edgeHot.frame fromView:self.window];
    }
    [self installBottomSwipeExit];
    if (self.edgeHot) [self.window bringSubviewToFront:self.edgeHot];
    // 0.2.0：scene 由我们自己创建，直接把面板尺寸作为 scene 的 frame 下发，
    // 应用会按面板真实尺寸重新布局，不再用 transform 缩放整幅画面。
    // 贴边半隐藏：整窗（含横幅和钮）一起横移出去，只留 26pt 在屏内。
    if (self.floating && !self.second && self.peekOffset != 0.0) {
        self.paneA.frame = CGRectOffset(self.paneA.frame, self.peekOffset, 0);
        if (!self.banner.hidden) self.banner.frame = CGRectOffset(self.banner.frame, self.peekOffset, 0);
        NSArray<UIButton *> *shift = @[self.killButton,self.swapButton,self.fullButton,self.closeButton,
                                       self.peekLeftButton,self.peekRightButton];
        for (UIButton *b in shift) if (!b.hidden) b.frame = CGRectOffset(b.frame, self.peekOffset, 0);
        self.resizeHandle.hidden = YES;
        self.resizeHandleLeft.hidden = YES;
    }
    NSArray<UIView *> *panes = self.paneB ? @[self.paneA,self.paneB] : @[self.paneA];
    BOOL bannerInset = NO;   // 按钮已经挪到窗外围，App 画面整块铺满
    for (UIView *pane in panes) {
        JBSHostedApp *hosted=pane==self.paneA ? self.first : self.second;
        hosted.view.transform=CGAffineTransformIdentity;
        CGRect content=pane.bounds;
        if (bannerInset && pane==self.paneA) content=CGRectMake(0,32,content.size.width,MAX(1,content.size.height-32));
        hosted.view.frame=content;
        if (self.liveDrag) {
            // 拖动过程只做等比缩放，跟随手指；松手后再真的让 App 重排。
            [hosted fitPresentationView];
        } else {
            [hosted setPaneFrame:content];
        }
    }
}
// 有些 App（微信这类安全校验重的）在我们的私有 scene 里会停在启动图。
// 12 秒还没有内容层就直说，别让用户对着白屏等。
- (void)watchForHang:(JBSHostedApp *)hosted {
    __weak typeof(self) weakSelf = self;
    __weak JBSHostedApp *weakHosted = hosted;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        JBSHostedApp *h = weakHosted; typeof(self) self = weakSelf;
        if (!self || !h || !((h == self.first) || (h == self.second))) return;
        if ([h sceneIsReady] && [h contentLayerCount] > 0) { JBSClearCrashCountForBundle(h.bundleID); return; }
        // 第一轮自动救：很多"scene 就绪但空"的情况重挂一次呈现器就活了。
        [h reassertForeground];
        [h reattachIfEmpty];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            JBSHostedApp *h2 = weakHosted; typeof(self) s2 = weakSelf;
            if (!s2 || !h2 || !((h2 == s2.first) || (h2 == s2.second))) return;
            if ([h2 sceneIsReady] && [h2 contentLayerCount] > 0) return;
            NSString *name = JBSAppDisplayName(h2.bundleID);
            NSString *bundle = h2.bundleID;
            // 进程自己已经没了：这条路上再折腾只会再崩一次桌面，直接降级。
            if (![h2 processAlive]) {
                JBSMarkNativeOnly(bundle);
                JBSClearRiskyApp(bundle);
                JBSStatus(@"动作",[NSString stringWithFormat:@"%@ 在窗口里起不来（进程已退出），已改为卡片模式", name]);
                [s2 stopSession];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    typeof(self) s3 = weakSelf; if (!s3) return;
                    [s3 startFirst:bundle second:nil floating:YES];
                });
                return;
            }
            [JBSNotice showIn:s2.window.rootViewController.view
                        title:@"这个 App 的画面没接上"
                      message:[NSString stringWithFormat:@"%@ 已经在窗口里跑起来了，但它自己的界面没有接上我们这个窗口（强校验应用常见）。\n\n选「改用原生窗格」之后，这个应用会由系统正规全屏启动、再缩进窗口，下次直接这样打开，不再反复卡在这里。", name]
                      actions:@[@{@"title":@"改用原生窗格（推荐）",@"handler":^{
                          typeof(self) ss = weakSelf; if (!ss) return;
                          JBSMarkNativeOnly(bundle);
                          JBSClearRiskyApp(bundle);
                          [ss stopSession];
                          dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC)),
                                         dispatch_get_main_queue(), ^{
                              typeof(self) s3 = weakSelf; if (!s3) return;
                              [s3 startFirst:bundle second:nil floating:YES];
                          });
                      }},
                                @{@"title":@"全屏打开一次",@"handler":^{
                                    typeof(self) ss = weakSelf; if (!ss) return;
                                    [ss stopSession];
                                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.25*NSEC_PER_SEC)),
                                                   dispatch_get_main_queue(), ^{
                                        JBSLaunchBundleOffMain(bundle);
                                    });
                                }},
                                @{@"title":@"关掉分屏",@"handler":^{
                                    typeof(self) ss = weakSelf; if (!ss) return;
                                    [ss stopSession];
                                }},
                                @{@"title":@"再等等",@"cancel":@YES}]];
        });
    });
}

// 一键结束我们拉起的 App 进程：分屏/小窗里开过的应用会一直占后台，久了发烫。
- (NSMutableArray<NSDictionary *> *)orphanProcs {
    if (!_orphanProcs) _orphanProcs=[NSMutableArray array];
    return _orphanProcs;
}

- (void)killHostedProcesses {
    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    NSMutableArray<JBSHostedApp *> *apps = [NSMutableArray array];
    if (self.first) [apps addObject:self.first];
    if (self.second) [apps addObject:self.second];
    for (JBSHostedApp *app in apps) {
        if (app.pid > 0) [targets addObject:@{@"pid": @(app.pid), @"bundle": app.bundleID ?: @""}];
    }
    [targets addObjectsFromArray:self.orphanProcs];
    BOOL stopped = [self stopSession];
    // 杀之前逐个核对 pid 现在挂的是不是这个应用：pid 会被系统复用，
    // 杀错一个就是一次注销，宁可留着不杀。
    NSUInteger killed = 0, skipped = 0;
    NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
    for (NSDictionary *target in targets) {
        NSNumber *pidNum = target[@"pid"];
        if (![pidNum isKindOfClass:NSNumber.class]) continue;
        if ([seen containsObject:pidNum]) continue;
        [seen addObject:pidNum];
        pid_t pid = (pid_t)pidNum.intValue;
        NSString *bundle = target[@"bundle"];
        if (![bundle isKindOfClass:NSString.class] || !bundle.length) { skipped++; continue; }
        if (!JBSProcessBelongsToBundle(pid, bundle)) { skipped++; continue; }
        if (kill(pid, SIGKILL) == 0) killed++;
    }
    [self.orphanProcs removeAllObjects];

    NSString *extra = skipped ? [NSString stringWithFormat:@"，%lu 个进程已经不是原应用，留着没动", (unsigned long)skipped] : @"";
    [JBSNotice showIn:self.window.rootViewController.view
                title:@"已结束进程"
              message:[NSString stringWithFormat:@"清理了 %lu 个应用进程%@%@。分屏已关闭。",
                       (unsigned long)killed, extra, stopped ? @"" : @"（部分会话未能完全恢复）"]
              actions:[NSArray arrayWithObject:@{@"title":@"好",@"cancel":@YES}]];
}

- (void)toggleMode {
    if (!self.second) return;   // 单窗模式没有可切换的对象
    self.floating=!self.floating; [self layoutStage];
}
- (void)dragDivider:(UIPanGestureRecognizer *)g {
    CGPoint delta=[g translationInView:self.stage];
    BOOL land=self.stage.bounds.size.width > self.stage.bounds.size.height;
    double span=land ? MAX(1,self.stage.bounds.size.width-10)
                     : MAX(1,self.stage.bounds.size.height-[self safe].top-10);
    double d=land ? delta.x : delta.y;
    self.ratio=JBSClamp(self.ratio+d/span,.04,.96);
    [g setTranslation:CGPointZero inView:self.stage];
    self.liveDrag=(g.state!=UIGestureRecognizerStateEnded && g.state!=UIGestureRecognizerStateCancelled);
    if (g.state==UIGestureRecognizerStateEnded) {
        // 拖到最上/最下就退出那一侧，剩下那个铺满；拖回中间则继续对半分。
        if (self.second && self.ratio <= 0.10) { self.ratio=0.5; [self exitPaneTop:YES]; return; }
        if (self.second && self.ratio >= 0.90) { self.ratio=0.5; [self exitPaneTop:NO]; return; }
        // 松手吸附到对半 / 三七 / 七三，别停在别扭的比例上。
        for (NSNumber *target in @[@0.3,@0.5,@0.7])
            if (fabs(self.ratio-target.doubleValue) < 0.06) { self.ratio=target.doubleValue; break; }
        self.liveDrag=NO;
        CFPreferencesSetAppValue(CFSTR("SplitRatio"), (__bridge CFPropertyListRef)@(self.ratio), CFSTR("com.jiboteng.split"));
        CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    }
    [self layoutStage];
}

// 退出单侧：top=YES 关掉上半，下半铺满；top=NO 反之。
- (void)exitPaneTop:(BOOL)top {
    if (!self.second) return;
    JBSHostedApp *drop = top ? self.first : self.second;
    JBSHostedApp *keep = top ? self.second : self.first;
    if (!drop || !keep) return;
    [drop stop];
    [drop.view removeFromSuperview];
    self.first = keep;
    self.second = nil;
    if (self.paneB) { [self.paneB removeFromSuperview]; self.paneB=nil; }
    [self.paneA addSubview:keep.view];
    keep.view.transform=CGAffineTransformIdentity;
    self.paneA.hidden=NO;
    self.floating=NO;
    self.soloPane=YES;
    self.divider.hidden=YES;
    [self layoutStage];
}

// 单击分隔条：弹出“交换 / 转小窗 / 结束分屏”。
// 把面板里的应用用系统原生方式全屏打开：只有原生前台场景，键盘才会弹。
- (void)openPaneNatively:(JBSHostedApp *)hosted {
    if (!hosted) return;
    NSString *bundle=hosted.bundleID;
    [self closeSession];
    if (!bundle.length) return;
    // 同样放后台：原生打开是同步阻塞的，留在主线程会卡住桌面。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.2*NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        JBSLaunchBundleOffMain(bundle);
    });
}

// 交换上下两个面板（连同它们的 App 一起换）。
- (void)swapPanes {
    JBSHostedApp *a = self.first, *b = self.second;
    if (!a || !b) return;
    self.first = b; self.second = a;
    [a.view removeFromSuperview];
    [b.view removeFromSuperview];
    [self.paneA addSubview:self.first.view];
    if (self.paneB) [self.paneB addSubview:self.second.view];
    [self layoutStage];
}

// 双击分隔条回到对半。
- (void)resetDivider:(UITapGestureRecognizer *)g {
    if (g.state!=UIGestureRecognizerStateEnded) return;
    self.ratio=0.5; [self layoutStage];
}
- (void)rememberFloatingFrame {
    CFPreferencesSetAppValue(CFSTR("FloatingFrame"),
                             (__bridge CFStringRef)NSStringFromCGRect(self.floatingFrame),
                             CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
}

// 贴边收起：窗口藏起来，边缘留一个带 App 图标的圆角标签。
- (void)collapseFloating {
    if (self.second || !self.first) return;
    CGRect area = cg(JBSUsableRect(jr(self.stage.bounds), [self safe]));
    CGRect f = self.floatingFrame;
    BOOL left = (f.origin.x - area.origin.x) <= (CGRectGetMaxX(area) - CGRectGetMaxX(f));
    [self collapseFloatingToSide:left];
}

// 贴边收起：窗口藏起来，屏幕边上留一颗半隐藏的方块按钮（一半在屏外，一半能点）。
- (void)collapseFloatingToSide:(BOOL)left {
    if (self.second || !self.first) return;
    CGRect area = cg(JBSUsableRect(jr(self.stage.bounds), [self safe]));
    CGFloat tagW = 52, tagH = 52;
    CGFloat y = JBSClamp(CGRectGetMidY(self.floatingFrame)-tagH/2, area.origin.y+8,
                         CGRectGetMaxY(area)-tagH-8);
    self.collapsed = YES;
    self.peekOffset = 0;
    self.paneA.hidden = YES;
    self.banner.hidden = YES;
    self.resizeHandle.hidden = YES; self.resizeHandleLeft.hidden = YES; self.grip.hidden = YES;
    self.closeButton.hidden = YES; self.killButton.hidden = YES;
    self.swapButton.hidden = YES; self.fullButton.hidden = YES;
    self.peekLeftButton.hidden = YES; self.peekRightButton.hidden = YES;
    // 方块中心正好压在屏幕边缘上：一半露在外面，看着就是"半藏着"。
    CGFloat tagX = left ? (area.origin.x - tagW/2.0)
                        : (CGRectGetMaxX(area) - tagW/2.0);
    self.collapseTag.frame = CGRectMake(tagX, y, tagW, tagH);
    UIImage *icon = JBSIconAtSize(JBSAppIconImage(self.first.bundleID), 32);
    [self.collapseTag setImage:icon forState:UIControlStateNormal];
    [self.collapseTag setTitle:icon ? @"" : JBSAppDisplayName(self.first.bundleID)
                     forState:UIControlStateNormal];
    self.collapseTag.hidden = NO;
    [self.stage bringSubviewToFront:self.collapseTag];
}

// 贴到左边/右边：窗口收起，屏边留一颗半隐藏的方块按钮，点一下展开。
- (void)peekLeft  { [self peekTo:-1]; }
- (void)peekRight { [self peekTo:1]; }

- (void)peekTo:(NSInteger)dir {
    if (!self.floating || self.second || !self.first) return;
    [self collapseFloatingToSide:(dir < 0)];
}

// 点一下屏边那条：滑回完整显示。
- (void)tapPeekStrip:(UITapGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateEnded) return;
    if (self.peekOffset == 0.0) return;
    CGPoint p = [g locationInView:self.stage];
    if (CGRectContainsPoint(self.paneA.frame, p)) {
        self.peekOffset = 0.0;
        [self layoutStage];
    }
}

// 点标签展开回原来的悬浮窗。
- (void)expandFloating {
    if (!self.collapsed) return;
    self.collapsed = NO;
    self.collapseTag.hidden = YES;
    self.paneA.hidden = NO;
    self.banner.hidden = NO;
    [self layoutStage];
    // 从贴边方块展开时给一点弹性：从方块中心弹开，别硬生生出现。
    CGRect from = self.collapseTag ? self.collapseTag.frame : CGRectZero;
    if (CGRectIsEmpty(from)) return;
    CGPoint center = CGPointMake(CGRectGetMidX(from), CGRectGetMidY(from));
    CGRect target = self.paneA.frame;
    CGFloat sx = MAX(0.12, from.size.width / MAX(1, target.size.width));
    self.paneA.transform = CGAffineTransformMakeScale(sx, sx);
    self.paneA.center = center;
    self.banner.alpha = 0;
    [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.3
                        options:UIViewAnimationOptionCurveEaseOut|UIViewAnimationOptionBeginFromCurrentState
                     animations:^{
        self.paneA.transform = CGAffineTransformIdentity;
        self.paneA.frame = target;
        self.banner.alpha = 1;
    } completion:nil];
}

/* 顶栏「搜索」：直接弹出搜索框，搜到谁就点谁，一下以小窗打开。
 * 不经过"选两个"的分屏流程，所以面板是以小窗模式打开、并且一进来就展开键盘。 */
- (void)searchToFloat {
    if (![self optedIn]) return;
    if (self.recoveryFailed) {
        [self showError:@"上一次会话没恢复完，先点重试恢复，再搜索。"];
        return;
    }
    NSMutableArray<NSString *> *favorites=[NSMutableArray array];
    for (NSString *bundle in JBSStarredApps())
        if ([bundle isKindOfClass:NSString.class] && bundle.length && ![favorites containsObject:bundle])
            [favorites addObject:bundle];
    NSMutableArray<NSString *> *installed=[NSMutableArray array];
    for (NSDictionary *app in JBSInstalledAppList()) {
        NSString *bundle=app[@"id"];
        if ([bundle isKindOfClass:NSString.class] && bundle.length) [installed addObject:bundle];
    }
    BOOL hadStage=(self.stage!=nil);
    if (hadStage) self.stage.hidden=YES;
    for (UIView *v in self.window.subviews) {
        if ([v isKindOfClass:JBSSplitSheet.class] || [v isKindOfClass:JBSNotice.class] ||
            [v isKindOfClass:JBSAppPicker.class]) [v removeFromSuperview];
    }
    JBSSplitSheet *sheet=[JBSSplitSheet showIn:self.window
                                     floating:YES
                                    favorites:favorites
                                    installed:installed
                                 pendingFirst:nil];
    __weak typeof(self) weak=self;
    sheet.onPickApp=^(NSString *bundleID, BOOL floating){
        typeof(self) s=weak; if (!s) return;
        [s startFirst:bundleID second:nil floating:YES];
    };
    sheet.onClose=^{
        typeof(self) s=weak; if (!s) return;
        if (!hadStage) return;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(0.22*NSEC_PER_SEC)),
                       dispatch_get_main_queue(),^{
            typeof(self) s2=weak; if (!s2) return;
            if (s2.pendingFirst.length || !s2.stage) return;
            s2.stage.hidden=NO;
        });
    };
    sheet.onPickFullScreen=^(NSString *bundleID){
        typeof(self) s=weak; if (!s) return;
        [s openAppFullScreen:bundleID];
    };
    sheet.onKill=^{
        typeof(self) s=weak; if (!s) return;
        [s killHostedProcesses];
    };
    sheet.onCancelSession=^{
        typeof(self) s=weak; if (!s) return;
        [s closeSession];
    };
    [sheet beginSearch];
}

// 顶栏那个 ⤢：把当前这个面板切到全屏。卡片模式走"切过去"，真面板走原生打开。
// 双击某块面板最上面 44pt：直接把这块切到全屏。
- (void)fullScreenPane:(JBSHostedApp *)hosted {
    if (!hosted) return;
    if (hosted.borrowed) { [self enterNativeApp:hosted.bundleID]; return; }
    [self openPaneNatively:hosted];
}

- (void)doubleTapPaneTop:(UITapGestureRecognizer *)g {
    if (g.state!=UIGestureRecognizerStateEnded) return;
    if (self.floating || self.collapsed) return;
    CGPoint p=[g locationInView:self.stage];
    if (self.paneA && !self.paneA.hidden &&
        CGRectContainsPoint(self.paneA.frame,p) &&
        p.y <= CGRectGetMinY(self.paneA.frame)+44) {
        [self fullScreenPane:self.first]; return;
    }
    if (self.paneB && !self.paneB.hidden &&
        CGRectContainsPoint(self.paneB.frame,p) &&
        p.y <= CGRectGetMinY(self.paneB.frame)+44) {
        [self fullScreenPane:self.second]; return;
    }
}

- (void)fullScreenCurrent {
    JBSHostedApp *hosted=self.first;
    if (!hosted) return;
    if (hosted.borrowed) { [self enterNativeApp:hosted.bundleID]; return; }
    [self openPaneNatively:hosted];
}

- (void)layoutHomePill {
    if (!self.homePill || !self.window) return;
    CGFloat wd=58, h=30;
    CGRect saved=CGRectZero;
    id value=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("HomePillFrame"),
                                                             CFSTR("com.jiboteng.split"));
    if ([value isKindOfClass:NSString.class]) saved=CGRectFromString(value);
    CGRect frame=(saved.size.width>10) ? saved
        : CGRectMake(self.window.bounds.size.width-wd-6, CGRectGetMidY(self.window.bounds)+40, wd, h);
    frame.size=CGSizeMake(wd,h);
    CGFloat maxX=self.window.bounds.size.width-wd, maxY=self.window.bounds.size.height-h;
    frame.origin.x=MAX(0,MIN(maxX,frame.origin.x));
    frame.origin.y=MAX(0,MIN(maxY,frame.origin.y));
    self.homePill.frame=frame;
    self.homePill.layer.cornerRadius=h/2;
}

- (void)dragHomePill:(UIPanGestureRecognizer *)g {
    UIView *pill=self.homePill;
    if (!pill) return;
    CGPoint delta=[g translationInView:self.window];
    CGRect frame=pill.frame;
    frame.origin.x+=delta.x; frame.origin.y+=delta.y;
    CGFloat maxX=self.window.bounds.size.width-frame.size.width;
    CGFloat maxY=self.window.bounds.size.height-frame.size.height;
    frame.origin.x=MAX(0,MIN(maxX,frame.origin.x));
    frame.origin.y=MAX(0,MIN(maxY,frame.origin.y));
    pill.frame=frame;
    [g setTranslation:CGPointZero inView:self.window];
    if (g.state==UIGestureRecognizerStateEnded || g.state==UIGestureRecognizerStateCancelled) {
        CFPreferencesSetAppValue(CFSTR("HomePillFrame"),
                                 (__bridge CFStringRef)NSStringFromCGRect(frame),
                                 CFSTR("com.jiboteng.split"));
        CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    }
}

/* openApplication 是同步阻塞调用：在 SpringBoard 主线程上直接发，整个桌面会停住几秒
 * 才反应过来（就是"点了卡半天"）。所以放到后台队列发，界面先让位。 */
static BOOL JBSLaunchBundleOffMain(NSString *bundle) {
    Class wsClass=NSClassFromString(@"LSApplicationWorkspace");
    SEL def=NSSelectorFromString(@"defaultWorkspace");
    SEL open=NSSelectorFromString(@"openApplicationWithBundleID:");
    if (wsClass && [wsClass respondsToSelector:def]) {
        id ws=((id(*)(id,SEL))objc_msgSend)((id)wsClass,def);
        if (ws && [ws respondsToSelector:open] &&
            ((BOOL(*)(id,SEL,id))objc_msgSend)(ws,open,bundle)) return YES;
    }
    Class svcClass=NSClassFromString(@"FBSOpenApplicationService");
    Class optClass=NSClassFromString(@"FBSOpenApplicationOptions");
    if (svcClass && optClass) {
        SEL endpoint=NSSelectorFromString(@"serviceWithDefaultShellEndpoint");
        id svc=[svcClass respondsToSelector:endpoint]
            ? ((id(*)(id,SEL))objc_msgSend)((id)svcClass,endpoint) : nil;
        SEL optSel=NSSelectorFromString(@"optionsWithDictionary:");
        id options=[optClass respondsToSelector:optSel]
            ? ((id(*)(id,SEL,id))objc_msgSend)((id)optClass,optSel,@{}) : nil;
        SEL openSel=NSSelectorFromString(@"openApplication:withOptions:error:");
        if (svc && options && [svc respondsToSelector:openSel]) {
            NSError *error=nil;
            if (((BOOL(*)(id,SEL,id,id,NSError**))objc_msgSend)(svc,openSel,bundle,options,&error)) return YES;
        }
    }
    return NO;
}

// 切到微信这类应用的全屏：分屏整个让位，屏幕上只留一颗"分屏"胶囊。
// 面板「全屏打开」：不建舞台，直接用系统入口把这个应用整屏拉起来。
// 手上已有分屏/小窗会话就先收掉，避免舞台留在后面挡着。
- (void)openAppFullScreen:(NSString *)bundle {
    if (!bundle.length) return;
    BOOL hadSession = (self.first != nil || self.second != nil || self.stage != nil);
    if (hadSession) {
        [self stopSession];
        [self enterNativeApp:bundle];
        return;
    }
    JBSStatus(@"动作",[NSString stringWithFormat:@"全屏打开 %@", JBSAppDisplayName(bundle)]);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        BOOL ok = JBSLaunchBundleOffMain(bundle);
        dispatch_async(dispatch_get_main_queue(),^{
            if (!ok) {
                JBSStatus(@"失败",[NSString stringWithFormat:@"全屏打开 %@ 被系统拒绝", JBSAppDisplayName(bundle)]);
            }
        });
    });
}

- (void)enterNativeApp:(NSString *)bundle {
    if (!bundle.length) return;
    JBSStatus(@"动作",[NSString stringWithFormat:@"切到全屏 %@",JBSAppDisplayName(bundle)]);
    self.window.swipeEnabled=NO;
    self.homePill.hidden=NO;
    [self layoutHomePill];
    [self.window bringSubviewToFront:self.homePill];
    __weak typeof(self) weak=self;
    // 让位用 0.16 秒淡出，不硬切；启动在后台发，主线程一直能响应。
    [UIView animateWithDuration:0.16 animations:^{
        typeof(self) s=weak; if (!s) return;
        s.stage.alpha=0; s.launcher.alpha=0;
    } completion:^(BOOL finished) {
        typeof(self) s=weak; if (!s) return;
        s.stage.hidden=YES; s.stage.alpha=1;
        s.launcher.hidden=YES; s.launcher.alpha=1;
    }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0),^{
        BOOL ok=JBSLaunchBundleOffMain(bundle);
        dispatch_async(dispatch_get_main_queue(),^{
            typeof(self) s=weak; if (!s) return;
            JBSTrace([NSString stringWithFormat:@"切到全屏 %@ 结果=%@",bundle,ok?@"已下发":@"系统拒绝"]);
            if (!ok)
                [s showError:[NSString stringWithFormat:@"系统拒绝启动 %@。可到 Filza 打开 /var/mobile/Library/JiboSplit/trace.log 看具体卡在哪条。",JBSAppDisplayName(bundle)]];
        });
    });
}

// 从全屏应用回到分屏：舞台整块回来，胶囊收起来。
- (void)backToSplit {
    self.homePill.hidden=YES;
    self.window.swipeEnabled=YES;
    // 原生窗格模式：没有 stage，把那个 App 的 scene 恢复成整屏，交还系统。
    if (self.nativeOnlyBundle.length) {
        NSString *bundle=self.nativeOnlyBundle;
        self.nativeOnlyBundle=nil;
        id scene=[self findSystemSceneForBundle:bundle];
        if (scene) {
            CGRect full=UIScreen.mainScreen.bounds;
            [self applyFrame:full toScene:scene];
        }
        JBSStatus(@"动作",[NSString stringWithFormat:@"退出原生窗格 %@",JBSAppDisplayName(bundle)]);
        [self.homePill setTitle:@"分屏" forState:UIControlStateNormal];
        return;
    }
    if (self.stage) { self.stage.hidden=NO; [self layoutStage]; }
    else self.launcher.hidden=NO;
}

- (void)dragWindow:(UIPanGestureRecognizer *)g {
    if (!self.floating) return;
    if (self.collapsed) [self expandFloating];
    if (self.peekOffset != 0.0) { self.peekOffset = 0.0; [self layoutStage]; }
    CGPoint d=[g translationInView:self.stage];
    self.floatingFrame=CGRectOffset(self.floatingFrame,d.x,d.y);
    [g setTranslation:CGPointZero inView:self.stage];
    if (g.state==UIGestureRecognizerStateEnded) {
        // 松手靠近左右边缘就贴合过去，别让窗口停在半截位置。
        CGRect area = cg(JBSUsableRect(jr(self.stage.bounds), [self safe]));
        CGRect frame = self.floatingFrame;
        CGFloat leftGap = frame.origin.x - area.origin.x;
        CGFloat rightGap = CGRectGetMaxX(area) - CGRectGetMaxX(frame);
        if (leftGap < 28) frame.origin.x = area.origin.x + 8;
        else if (rightGap < 28) frame.origin.x = CGRectGetMaxX(area) - frame.size.width - 8;
        self.floatingFrame = frame;
        [self rememberFloatingFrame];
        // 拖到边上就半隐藏：整窗滑出去，只留一条边，点一下滑回来。
        if (!self.second && leftGap <= 16) [self peekLeft];
        else if (!self.second && rightGap <= 16) [self peekRight];
    }
    [self layoutStage];
}
// 悬浮窗统一按屏幕比例：App 整屏渲染后缩进来刚好铺满，不会出现大黑边。
- (CGFloat)floatingRatio {
    CGSize screen = UIScreen.mainScreen.bounds.size;
    if (screen.width < 100 || screen.height < 100) return 2.0;
    return screen.height / screen.width;
}

- (CGRect)fitFloating:(CGRect)proposed {
    /* 只用宽度做唯一自变量，高度永远 = 宽度 × 屏幕比例。
     * 以前一次钳制要过两道：JBSFloatingRect（内部最小 180）再按高度回算宽度，
     * 于是 150 会被顶回 180、高度又按 150 算，两次布局交替拿到 150 和 180 ——
     * 表现就是缩到最小以后来回跳大小。现在这里不再走那道 180 的下限。 */
    CGRect area = cg(JBSUsableRect(jr(self.stage.bounds), [self safe]));
    CGFloat ratio = MAX(0.5, [self floatingRatio]);
    CGFloat maxW = MIN(area.size.width - 8, (area.size.height - 8) / ratio);
    CGFloat minW = MIN(150, maxW);   // 下限 150：再小顶栏四颗就压到一起了
    CGFloat w = isfinite(proposed.size.width) ? proposed.size.width : minW;
    w = JBSClamp(w, minW, maxW);
    CGFloat h = w * ratio;
    CGFloat x = isfinite(proposed.origin.x) ? proposed.origin.x : area.origin.x;
    CGFloat y = isfinite(proposed.origin.y) ? proposed.origin.y : area.origin.y;
    x = JBSClamp(x, area.origin.x, CGRectGetMaxX(area) - w);
    y = JBSClamp(y, area.origin.y, CGRectGetMaxY(area) - h);
    return CGRectMake(x, y, w, h);
}

- (void)resizeWindow:(UIPanGestureRecognizer *)g {
    CGPoint d=[g translationInView:self.stage];
    [g setTranslation:CGPointZero inView:self.stage];
    if (!self.floating) return;
    CGRect r = self.floatingFrame;
    if (r.size.width < 1) return;
    BOOL fromLeft = (g.view == self.resizeHandleLeft);
    CGFloat ratio = [self floatingRatio];
    CGRect area = cg(JBSUsableRect(jr(self.stage.bounds), [self safe]));
    CGFloat cap = MIN(area.size.width - 8, (area.size.height - 8) / ratio);
    // 最小 150pt 宽（原来 220）：还能缩两档，App 内容会挤，但窗口本身不会塌。
    CGFloat w = JBSClamp(r.size.width + (fromLeft ? -d.x : d.x), MIN(150, cap), cap);
    CGFloat newX = fromLeft ? CGRectGetMaxX(r) - w : r.origin.x;
    newX = JBSClamp(newX, area.origin.x, CGRectGetMaxX(area) - w);
    self.floatingFrame = CGRectMake(newX, r.origin.y, w, w * ratio);
    if (g.state==UIGestureRecognizerStateEnded) {
        // 松手靠近左右边缘就贴合过去，别让窗口停在半截位置。
        CGRect area = cg(JBSUsableRect(jr(self.stage.bounds), [self safe]));
        CGRect frame = self.floatingFrame;
        CGFloat leftGap = frame.origin.x - area.origin.x;
        CGFloat rightGap = CGRectGetMaxX(area) - CGRectGetMaxX(frame);
        if (leftGap < 28) frame.origin.x = area.origin.x + 8;
        else if (rightGap < 28) frame.origin.x = CGRectGetMaxX(area) - frame.size.width - 8;
        self.floatingFrame = frame;
        [self rememberFloatingFrame];
    }
    [self layoutStage];
}
- (BOOL)stopSession {
    return [self stopSessionKeepingApps:NO];
}

- (BOOL)stopSessionKeepingApps:(BOOL)keepApps {
    NSAssert(NSThread.isMainThread,@"main queue only");
    pid_t keepFirst = (keepApps && self.first.pid > 0) ? (pid_t)self.first.pid : -1;
    pid_t keepSecond = (keepApps && self.second.pid > 0) ? (pid_t)self.second.pid : -1;
    uint64_t token=_session.generation;
    JBSSessionBeginStop(&_session,token);
    BOOL firstStopped=!self.first || [self.first stopKeepingProcess:keepApps];
    BOOL secondStopped=!self.second || [self.second stopKeepingProcess:keepApps];
    if (keepApps) {
        if (keepFirst > 0) [self.orphanProcs addObject:@{@"pid": @(keepFirst), @"bundle": self.first.bundleID ?: @""}];
        if (keepSecond > 0) [self.orphanProcs addObject:@{@"pid": @(keepSecond), @"bundle": self.second.bundleID ?: @""}];
    }
    JBSSceneGateClear();
    CFPreferencesSetAppValue(CFSTR("SessionActive"), (__bridge CFPropertyListRef)@NO, CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    if (firstStopped) self.first=nil;
    if (secondStopped) self.second=nil;
    [self.stage removeFromSuperview]; self.stage=nil;
    self.paneA=nil; self.paneB=nil; self.bar=nil; self.closeButton=nil; self.killButton=nil;
    // 这里原来 removeObserver:self：把 init 里注册的方向监听一起卸了，
    // 结果关一次会话后旋转就再也不响应，只能注销。只摘键盘那几个。
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIKeyboardWillShowNotification object:nil];
    [NSNotificationCenter.defaultCenter removeObserver:self name:UIKeyboardWillHideNotification object:nil];
    self.keyboardRelay=NO;
    self.collapseTag=nil; self.exitBar=nil; self.exitHot=nil;
    self.collapsed=NO; self.soloPane=NO; self.liveDrag=NO; self.swipeExitFired=NO;
    self.peekOffset=0;
    self.statusFill=nil; self.dividerPill=nil; self.resizeHandle=nil; self.resizeHandleLeft=nil;
    self.banner=nil; self.divider=nil; self.grip=nil; self.swapButton=nil;
    self.orderButton=nil; self.floatButton=nil; self.splitShell=nil;
    self.peekLeftButton=nil; self.peekRightButton=nil;
    [self.keyboardTimer invalidate]; self.keyboardTimer=nil; self.keyboardInset=0;
    if (self.swipeUpExit) { [self.window removeGestureRecognizer:self.swipeUpExit]; self.swipeUpExit=nil; }
    self.riskConfirmed=NO;
    BOOL restored=JBSCleanupFinishSession(&_session,token,firstStopped,secondStopped);
    self.recoveryFailed=!restored;
    // 会话正常收尾就清掉"上次把桌面带崩"的标记：否则一次崩溃之后，
    // 每次启动都要多弹一次确认框，用户会觉得插件一直不正常。
    if (restored && self.crashGuard) {
        self.crashGuard=NO;
        CFPreferencesSetAppValue(CFSTR("CrashGuard"), (__bridge CFPropertyListRef)@NO, CFSTR("com.jiboteng.split"));
        CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    }
    self.launcher.hidden=NO;
    self.launcher.frame=CGRectMake(12,190,restored ? 64 : 104,46);
    [self.launcher setTitle:restored ? @"分屏" : @"重试恢复" forState:UIControlStateNormal];
    [self placeLauncher];
    return restored;
}
- (void)closeSession {
    self.homePill.hidden=YES;
    self.window.swipeEnabled=YES;
    // 关闭只收窗口：应用照旧在后台跑，想彻底停掉点顶栏「结束」。
    if (![self stopSessionKeepingApps:YES] && ![self locked]) {
        dispatch_async(dispatch_get_main_queue(),^{
            if (self.recoveryFailed) [self showError:@"恢复未完成；原会话与恢复状态已保留，禁止新建。请点“重试恢复”；仍失败请关闭目标应用，必要时重启桌面。关闭开关不代表恢复成功。"];
        });
    }
}
@end
