#import "JBSFavorites.h"
#import <objc/message.h>

/* 收藏应用与快捷组合都写在偏好域 com.jiboteng.split 里，和开关同一个域，
 * 设置页、SpringBoard 两边读到的永远是同一份。 */
static NSString *const JBSFavDomain=@"com.jiboteng.split";
static NSString *const JBSFavStarsKey=@"StarredApps";
static NSString *const JBSFavPairsKey=@"QuickPairs";

static NSArray *JBSPrefArray(NSString *key) {
    CFPropertyListRef value=CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                       (__bridge CFStringRef)JBSFavDomain);
    NSArray *result=@[];
    if (value) {
        if (CFGetTypeID(value)==CFArrayGetTypeID()) result=[(__bridge NSArray *)value copy];
        CFRelease(value);
    }
    return result;
}
static void JBSSetPrefArray(NSString *key, NSArray *array) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)array,
                             (__bridge CFStringRef)JBSFavDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)JBSFavDomain);
}

NSString *JBSAppDisplayName(NSString *bundleID) {
    Class proxyClass=NSClassFromString(@"LSApplicationProxy");
    SEL makeSel=NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (proxyClass && [proxyClass respondsToSelector:makeSel]) {
        id proxy=((id (*)(id, SEL, id))objc_msgSend)((id)proxyClass, makeSel, bundleID);
        SEL nameSel=NSSelectorFromString(@"localizedName");
        if (proxy && [proxy respondsToSelector:nameSel]) {
            NSString *name=((id (*)(id, SEL))objc_msgSend)(proxy, nameSel);
            if ([name isKindOfClass:NSString.class] && name.length) return name;
        }
    }
    return bundleID;
}

// 悬浮窗贴边收起后，小标签上要显示 App 图标。
UIImage *JBSAppIconImage(NSString *bundleID) {
    if (!bundleID.length) return nil;
    // 桌面里最可靠的取图标方式：直接用系统的图标接口，不需要解析 App 包。
    SEL iconSel=NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:iconSel]) {
        UIImage *image=((id(*)(id,SEL,id,int,double))objc_msgSend)((id)UIImage.class,iconSel,bundleID,2,3.0);
        if ([image isKindOfClass:UIImage.class]) return image;
    }
    Class proxyClass=NSClassFromString(@"LSApplicationProxy");
    SEL makeSel=NSSelectorFromString(@"applicationProxyForIdentifier:");
    if (!proxyClass || ![proxyClass respondsToSelector:makeSel]) return nil;
    id proxy=((id (*)(id, SEL, id))objc_msgSend)((id)proxyClass, makeSel, bundleID);
    SEL dataSel=NSSelectorFromString(@"iconDataForVariant:");
    if (!proxy || ![proxy respondsToSelector:dataSel]) return nil;
    for (int v=2;v>=0;--v) {
        NSData *data=((id (*)(id, SEL, int))objc_msgSend)(proxy, dataSel, v);
        if (![data isKindOfClass:NSData.class] || !data.length) continue;
        UIImage *image=[UIImage imageWithData:data];
        if (image) return image;
    }
    return nil;
}

NSArray<NSString *> *JBSStarredApps(void) {
    NSMutableArray<NSString *> *result=[NSMutableArray array];
    for (id item in JBSPrefArray(JBSFavStarsKey))
        if ([item isKindOfClass:NSString.class] && [item length]) [result addObject:item];
    return result;
}
BOOL JBSIsStarred(NSString *bundleID) {
    return bundleID.length && [JBSStarredApps() containsObject:bundleID];
}
void JBSToggleStar(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableArray *stars=[JBSStarredApps() mutableCopy];
    if ([stars containsObject:bundleID]) [stars removeObject:bundleID];
    else [stars insertObject:bundleID atIndex:0];
    JBSSetPrefArray(JBSFavStarsKey, stars);
}

NSArray<NSDictionary *> *JBSQuickPairs(void) {
    NSMutableArray<NSDictionary *> *result=[NSMutableArray array];
    for (id item in JBSPrefArray(JBSFavPairsKey)) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *a=item[@"a"], *b=item[@"b"];
        if (![a isKindOfClass:NSString.class] || ![b isKindOfClass:NSString.class]) continue;
        if (!a.length || !b.length) continue;
        [result addObject:@{@"a":a,@"b":b,@"floating":@([item[@"floating"] boolValue])}];
    }
    return result;
}
void JBSAddQuickPair(NSString *first, NSString *second, BOOL floating) {
    if (!first.length || !second.length || [first isEqualToString:second]) return;
    NSMutableArray<NSDictionary *> *pairs=[NSMutableArray array];
    for (NSDictionary *pair in JBSQuickPairs()) {
        if ([pair[@"a"] isEqualToString:first] && [pair[@"b"] isEqualToString:second] &&
            [pair[@"floating"] boolValue]==floating) continue;
        [pairs addObject:pair];
    }
    [pairs insertObject:@{@"a":first,@"b":second,@"floating":@(floating)} atIndex:0];
    while (pairs.count>5) [pairs removeLastObject];
    JBSSetPrefArray(JBSFavPairsKey, pairs);
}
void JBSRemoveQuickPair(NSString *first, NSString *second, BOOL floating) {
    NSMutableArray<NSDictionary *> *pairs=[NSMutableArray array];
    for (NSDictionary *pair in JBSQuickPairs()) {
        if ([pair[@"a"] isEqualToString:first] && [pair[@"b"] isEqualToString:second] &&
            [pair[@"floating"] boolValue]==floating) continue;
        [pairs addObject:pair];
    }
    JBSSetPrefArray(JBSFavPairsKey, pairs);
}
/* 悬浮改成单应用小窗后，历史里"两个应用·悬浮"的组合含义已经变了，
 * 留着点了会误导，启动时一次性清掉（只影响快捷入口，不动收藏）。 */
void JBSPurgeFloatingPairs(void) {
    NSMutableArray<NSDictionary *> *pairs=[NSMutableArray array];
    for (NSDictionary *pair in JBSQuickPairs())
        if (![pair[@"floating"] boolValue]) [pairs addObject:pair];
    JBSSetPrefArray(JBSFavPairsKey, pairs);
}
NSString *JBSQuickPairLabel(NSDictionary *pair) {
    NSString *a=JBSAppDisplayName(pair[@"a"]);
    NSString *b=JBSAppDisplayName(pair[@"b"]);
    return [NSString stringWithFormat:@"%@ + %@ · %@", a, b,
                     [pair[@"floating"] boolValue] ? @"悬浮" : @"上下"];
}
