#import "JBS.h"
#import <objc/message.h>
#import <objc/runtime.h>
#include <string.h>

@protocol JBSHostInit <NSObject>
- (instancetype)initWithHostManager:(id)manager;
@end

// Narrow experimental backend. No ivar scans, PID manipulation, global
// deactivation hooks, fake screenshots, or assertions with guessed flags.
static const char *type(const char *s) {
    while (s && *s && strchr("rnNoORV",*s)) ++s;
    return s;
}
static BOOL sig(id o, NSString *name, const char *ret, NSArray<NSString *> *args) {
    SEL s=NSSelectorFromString(name);
    if (![o respondsToSelector:s]) return NO;
    NSMethodSignature *m=[o methodSignatureForSelector:s];
    if (!m || m.numberOfArguments!=args.count+2 || strcmp(type(m.methodReturnType),ret)) return NO;
    for (NSUInteger i=0;i<args.count;i++) {
        const char *actual=type([m getArgumentTypeAtIndex:i+2]);
        const char *wanted=args[i].UTF8String;
        if (wanted[0]=='@' ? actual[0]!='@' : strcmp(actual,wanted)!=0) return NO;
    }
    return YES;
}
static id obj(id o, NSString *name) {
    return sig(o,name,"@",@[]) ? ((id(*)(id,SEL))objc_msgSend)(o,NSSelectorFromString(name)) : nil;
}
static NSError *err(NSString *s) {
    return [NSError errorWithDomain:@"com.jiboteng.split.experimental" code:1
                           userInfo:@{NSLocalizedDescriptionKey:s}];
}

@interface JBSHostedApp ()
@property(nonatomic, readwrite) NSString *bundleID;
@property(nonatomic, readwrite) UIView *view;
@property(nonatomic) id scene;
@property(nonatomic) id hostManager;
@property(nonatomic) NSString *requester;
@property(nonatomic) BOOL enabledHost;
@property(nonatomic) BOOL changedForeground;
@property(nonatomic) BOOL originalForeground;
@end

@implementation JBSHostedApp
+ (NSString *)unavailableReason {
    NSOperatingSystemVersion v=NSProcessInfo.processInfo.operatingSystemVersion;
    if (v.majorVersion<15 || v.majorVersion>17 ||
        (v.majorVersion==17 && (v.minorVersion>3 || (v.minorVersion==3 && v.patchVersion>1))))
        return @"本工程的目标范围为 iOS 15.0–17.3.1，当前系统不在范围内。";
    if (!sig(NSClassFromString(@"SBApplicationController"),@"sharedInstance","@",@[]))
        return @"SBApplicationController 接口不可用，已停止。";
    Class wrapper=NSClassFromString(@"FBSceneHostWrapperView");
    if (!wrapper || ![wrapper isSubclassOfClass:UIView.class] ||
        ![wrapper instancesRespondToSelector:NSSelectorFromString(@"initWithHostManager:")])
        return @"此系统没有本实验后端需要的 FBSceneHostWrapperView 接口；不能据此宣称兼容。";
    return nil;
}
- (instancetype)initWithBundleID:(NSString *)bundleID {
    if ((self=[super init])) { _bundleID=[bundleID copy]; _requester=[@"JiboSplit-" stringByAppendingString:NSUUID.UUID.UUIDString]; }
    return self;
}
- (BOOL)updateForeground:(BOOL)foreground {
    id current=obj(self.scene,@"settings");
    id settings=[current respondsToSelector:@selector(mutableCopy)] ? [current mutableCopy] : nil;
    if (!settings || !sig(settings,@"setForeground:","v",@[@(@encode(BOOL))])) return NO;
    BOOL three=sig(self.scene,@"updateSettings:withTransitionContext:completion:","v",@[@"@",@"@",@"@"]);
    BOOL two=sig(self.scene,@"updateSettings:withTransitionContext:","v",@[@"@",@"@"]);
    if (!three && !two) return NO;
    ((void(*)(id,SEL,BOOL))objc_msgSend)(settings,NSSelectorFromString(@"setForeground:"),foreground);
    if (three) ((void(*)(id,SEL,id,id,id))objc_msgSend)(self.scene,NSSelectorFromString(@"updateSettings:withTransitionContext:completion:"),settings,nil,nil);
    else ((void(*)(id,SEL,id,id))objc_msgSend)(self.scene,NSSelectorFromString(@"updateSettings:withTransitionContext:"),settings,nil);
    return YES;
}
- (void)startWithCompletion:(void (^)(NSError *))completion {
    NSAssert(NSThread.isMainThread,@"main queue only");
    if (self.view || self.hostManager) { completion(err(@"此窗口已有启动会话。")); return; }
    NSString *reason=[JBSHostedApp unavailableReason];
    if (reason) { completion(err(reason)); return; }
    @try {
        id controller=obj(NSClassFromString(@"SBApplicationController"),@"sharedInstance");
        if (!sig(controller,@"applicationWithBundleIdentifier:","@",@[@"@"])) @throw err(@"无法查询应用。");
        id app=((id(*)(id,SEL,id))objc_msgSend)(controller,NSSelectorFromString(@"applicationWithBundleIdentifier:"),self.bundleID);
        // No guessed scene-ID substring search or force-launch. The tester must
        // open the app once. A nil/changed mainScene is a compatibility failure.
        self.scene=obj(app,@"mainScene");
        self.hostManager=obj(self.scene,@"hostManager");
        if (!self.hostManager) @throw err(@"未找到应用 mainScene/hostManager。请先打开该应用；仍失败说明本后端不适配该系统。");
        if (!sig(self.hostManager,@"enableHostingForRequester:orderFront:","v",@[@"@",@(@encode(BOOL))]) ||
            !sig(self.hostManager,@"disableHostingForRequester:","v",@[@"@"]))
            @throw err(@"应用窗口承载接口签名不匹配，未启用宿主。");
        id settings=obj(self.scene,@"settings");
        if (!sig(settings,@"isForeground",@encode(BOOL),@[])) @throw err(@"无法读取原前台状态，拒绝修改。");
        self.originalForeground=((BOOL(*)(id,SEL))objc_msgSend)(settings,NSSelectorFromString(@"isForeground"));
        if (!self.originalForeground) {
            self.changedForeground=YES; // Own the restoration attempt before entering private code.
            if (![self updateForeground:YES]) @throw err(@"无法可逆地设置应用前台状态。");
        }
        // Mark ownership BEFORE the private call, so exception cleanup also
        // attempts disable on this unique requester only.
        self.enabledHost=YES;
        ((void(*)(id,SEL,id,BOOL))objc_msgSend)(self.hostManager,NSSelectorFromString(@"enableHostingForRequester:orderFront:"),self.requester,YES);
        id allocated=[NSClassFromString(@"FBSceneHostWrapperView") alloc];
        if (!sig(allocated,@"initWithHostManager:","@",@[@"@"])) @throw err(@"宿主视图构造签名不匹配。");
        // A typed init declaration is used below, preserving ARC init-family ownership.
        self.view=[(id<JBSHostInit>)allocated initWithHostManager:self.hostManager];
        if (![self.view isKindOfClass:UIView.class]) @throw err(@"未获得有效宿主视图。");
        self.view.userInteractionEnabled=YES;
        completion(nil); // Only means native calls returned, NOT touch/keyboard certification.
    } @catch (id failure) {
        [self stop];
        completion([failure isKindOfClass:NSError.class] ? failure : err(@"系统窗口接口抛出异常，已尝试恢复。"));
    }
}
- (void)stop {
    NSAssert(NSThread.isMainThread,@"main queue only");
    [self.view removeFromSuperview]; self.view=nil;
    @try {
        if (self.enabledHost && self.hostManager)
            ((void(*)(id,SEL,id))objc_msgSend)(self.hostManager,NSSelectorFromString(@"disableHostingForRequester:"),self.requester);
    } @catch (id ignored) { NSLog(@"[JiboSplit] owned host teardown exception"); }
    @try {
        // Merge only foreground into the CURRENT settings; do not write an old
        // full settings snapshot over rotation or other system changes.
        if (self.changedForeground && ![self updateForeground:self.originalForeground])
            NSLog(@"[JiboSplit] foreground restoration was rejected");
    } @catch (id ignored) { NSLog(@"[JiboSplit] foreground restoration exception"); }
    self.enabledHost=NO; self.changedForeground=NO; self.hostManager=nil; self.scene=nil;
}
@end
