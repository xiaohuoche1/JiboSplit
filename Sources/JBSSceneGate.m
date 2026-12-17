#import "JBS.h"
#import <objc/runtime.h>
#import <objc/message.h>

// 为什么需要这一层：
// 我们自己造的 scene 由 FrontBoard 通过 FBSWorkspaceScenesClient 下发更新。
// SpringBoard 侧的通道会按"这个 App 是不是前台"过滤更新：被判成后台的 App，
// 它的 scene 收不到 foreground / 解抑制的更新，于是永远停在后台态——
// 表现就是第二个面板一片黑（第一个因为是最后拉起的，刚好有前台态）。
// 参考实现（LiveContainer MultitaskSupport）的做法就是在这个通道上放行
// "前台=YES" 或 "deactivationReasons=0" 的更新，其余丢弃。
//
// 0.2.0-alpha9 结论：这个思路在本机不成立。丢掉前景更新后 FrontBoard 认为场景
// 的更新从未被应用，渲染管线随之挂起 —— 连原本能显示的第一个面板也变黑。
// 因此 install 不再被调用（见 JBSEntry.m），文件保留备查。

static NSMutableSet<NSString *> *JBSGateBundles(void) {
    static NSMutableSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSMutableSet set]; });
    return set;
}

void JBSSceneGateTrack(NSString *bundleID) {
    if (!bundleID.length) return;
    @synchronized (JBSGateBundles()) { [JBSGateBundles() addObject:bundleID]; }
}

void JBSSceneGateClear(void) {
    @synchronized (JBSGateBundles()) { [JBSGateBundles() removeAllObjects]; }
}

static NSString *JBSGateSceneText(id sceneID) {
    if ([sceneID isKindOfClass:NSString.class]) return sceneID;
    NSString *text = nil;
    @try { text = [sceneID description]; } @catch (id ignored) {}
    return [text isKindOfClass:NSString.class] ? text : nil;
}

static BOOL JBSGateSceneIsOurs(id sceneID) {
    NSArray *bundles = nil;
    @synchronized (JBSGateBundles()) { bundles = JBSGateBundles().allObjects; }
    if (!bundles.count) return NO;
    NSString *text = JBSGateSceneText(sceneID);
    if (!text.length) return NO;
    for (NSString *bundle in bundles) {
        if (bundle.length && [text rangeOfString:bundle].location != NSNotFound) return YES;
    }
    return NO;
}

// 返回 YES 表示放行这条 settings 更新。
static BOOL JBSGateDecide(id sceneID, id diff) {
    if (!diff) return YES;
    if (!JBSGateSceneIsOurs(sceneID)) return YES;

    BOOL hasForeground = NO, foreground = YES;
    NSInteger deactivation = -1;
    @try {
        id changes = [diff valueForKey:@"changes"];
        SEL allSel = NSSelectorFromString(@"allSettings");
        SEL boolSel = NSSelectorFromString(@"boolForSetting:");
        if (changes && [changes respondsToSelector:allSel]) {
            id all = ((id (*)(id, SEL))objc_msgSend)(changes, allSel);
            if ([all isKindOfClass:NSIndexSet.class] && [all containsIndex:6] &&
                [changes respondsToSelector:boolSel]) {
                hasForeground = YES;
                foreground = ((BOOL (*)(id, SEL, unsigned long))objc_msgSend)(changes, boolSel, (unsigned long)6);
            }
        }
    } @catch (id ignored) {
        return YES;
    }
    @try {
        id other = [diff valueForKeyPath:@"otherSettingsDiff.changes"];
        SEL objectSel = NSSelectorFromString(@"objectForSetting:");
        if (other && [other respondsToSelector:objectSel]) {
            id value = ((id (*)(id, SEL, unsigned long))objc_msgSend)(other, objectSel, (unsigned long)3);
            if ([value respondsToSelector:@selector(integerValue)]) deactivation = [value integerValue];
        }
    } @catch (id ignored) {
        return YES;
    }

    if (hasForeground) return foreground;      // 只有"变成前台"才放行
    if (deactivation >= 0) return deactivation == 0;  // 被抑制的更新丢掉
    return YES;                                 // 其它（旋转、样式）照常
}

static IMP JBSGateOriginal = NULL;
static void JBSGateUpdate(id self, SEL _cmd, id sceneID, id diff, id context, id completion) {
    BOOL pass = YES;
    @try { pass = JBSGateDecide(sceneID, diff); } @catch (id ignored) { pass = YES; }
    if (!pass) return;
    if (JBSGateOriginal)
        ((void (*)(id, SEL, id, id, id, id))JBSGateOriginal)(self, _cmd, sceneID, diff, context, completion);
}

static BOOL JBSGateInstalled = NO;
void JBSSceneGateInstall(void) {
    if (JBSGateInstalled) return;
    Class cls = NSClassFromString(@"FBSWorkspaceScenesClient");
    SEL sel = NSSelectorFromString(@"sceneID:updateWithSettingsDiff:transitionContext:completion:");
    if (!cls || !sel) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    JBSGateOriginal = method_setImplementation(method, (IMP)JBSGateUpdate);
    JBSGateInstalled = (JBSGateOriginal != NULL);
    if (JBSGateInstalled) NSLog(@"[JiboSplit] scene gate installed");
}
