#import "JBSFavorites.h"
#import <objc/message.h>
#import <CoreFoundation/CoreFoundation.h>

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

static NSString *const JBSFavGroupsKey=@"StarredGroups";

NSArray<NSString *> *JBSStarGroups(void) {
    return @[@"常用", @"工作", @"生活"];
}

NSInteger JBSStarGroupOf(NSString *bundleID) {
    if (!bundleID.length) return 0;
    id value=(__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)JBSFavGroupsKey,
                                                             CFSTR("com.jiboteng.split"));
    if ([value isKindOfClass:NSDictionary.class]) {
        id g=[(NSDictionary *)value objectForKey:bundleID];
        if ([g respondsToSelector:@selector(integerValue)]) {
            NSInteger n=[g integerValue];
            if (n>=0 && n<=2) return n;
        }
    }
    return 0;   // 没记过的一律算「常用」
}

void JBSSetStarGroup(NSString *bundleID, NSInteger group) {
    if (!bundleID.length) return;
    if (group<0) group=0;
    if (group>2) group=2;
    id value=(__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)JBSFavGroupsKey,
                                                             CFSTR("com.jiboteng.split"));
    NSMutableDictionary *dict=[value isKindOfClass:NSDictionary.class]
        ? [value mutableCopy] : [NSMutableDictionary dictionary];
    dict[bundleID]=@(group);
    CFPreferencesSetAppValue((__bridge CFStringRef)JBSFavGroupsKey,
                             (__bridge CFPropertyListRef)dict, CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
}

NSArray<NSString *> *JBSStarredAppsInGroup(NSInteger group) {
    NSMutableArray<NSString *> *result=[NSMutableArray array];
    for (NSString *bid in JBSStarredApps())
        if (JBSStarGroupOf(bid)==group) [result addObject:bid];
    return result;
}

static NSString *const JBSFavRiskyKey=@"RiskyApps";
static NSString *const JBSFavNativeKey=@"NativeOnlyApps";
static NSString *const JBSFavPendingStartKey=@"PendingStart";

// 风险记录 24 小时后自动失效：一次误判不该让这个应用永远开不出来。
static const NSTimeInterval JBSRiskyTTL = 24 * 60 * 60;

NSArray<NSString *> *JBSRiskyApps(void) {
    NSMutableArray<NSString *> *result=[NSMutableArray array];
    NSTimeInterval now=NSDate.date.timeIntervalSince1970;
    BOOL expired=NO;
    for (id item in JBSPrefArray(JBSFavRiskyKey)) {
        if (![item isKindOfClass:NSString.class] || ![item length]) { expired=YES; continue; }
        // 新格式 "bundle|时间戳"；老格式是纯 bundle，当作已过期直接放行。
        NSArray<NSString *> *parts=[item componentsSeparatedByString:@"|"];
        NSString *bundle=parts.firstObject;
        if (!bundle.length) { expired=YES; continue; }
        NSTimeInterval stamp=parts.count>1 ? parts[1].doubleValue : 0;
        if (stamp <= 0 || now - stamp > JBSRiskyTTL) { expired=YES; continue; }
        if (![result containsObject:bundle]) [result addObject:bundle];
    }
    if (expired) {
        NSMutableArray *saved=[NSMutableArray array];
        for (NSString *bundle in result)
            [saved addObject:[NSString stringWithFormat:@"%@|%.0f", bundle, now]];
        JBSSetPrefArray(JBSFavRiskyKey, saved);
    }
    return result;
}
static NSString *const JBSFavCrashKey=@"CrashCounts";

static NSMutableDictionary<NSString *, NSNumber *> *JBSCrashMap(void) {
    NSMutableDictionary *map=[NSMutableDictionary dictionary];
    id raw=(__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)JBSFavCrashKey,
                                                          CFSTR("com.jiboteng.split"));
    if ([raw isKindOfClass:NSDictionary.class]) {
        for (id key in raw)
            if ([key isKindOfClass:NSString.class] && [raw[key] isKindOfClass:NSNumber.class])
                map[key]=raw[key];
    }
    return map;
}
NSInteger JBSCrashCountForBundle(NSString *bundleID) {
    if (!bundleID.length) return 0;
    return [JBSCrashMap()[bundleID] integerValue];
}
void JBSBumpCrashCountForBundle(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableDictionary *map=JBSCrashMap();
    map[bundleID]=@([map[bundleID] integerValue]+1);
    // 只记最近 12 个，别让它无限长。
    while (map.count>12) [map removeObjectForKey:map.allKeys.firstObject];
    CFPreferencesSetAppValue((__bridge CFStringRef)JBSFavCrashKey,
                             (__bridge CFPropertyListRef)map, CFSTR("com.jiboteng.split"));
}
void JBSClearCrashCountForBundle(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableDictionary *map=JBSCrashMap();
    if (!map[bundleID]) return;
    [map removeObjectForKey:bundleID];
    CFPreferencesSetAppValue((__bridge CFStringRef)JBSFavCrashKey,
                             (__bridge CFPropertyListRef)map, CFSTR("com.jiboteng.split"));
}

void JBSMarkRiskyApp(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableArray *list=[NSMutableArray array];
    NSString *entry=[NSString stringWithFormat:@"%@|%.0f", bundleID, NSDate.date.timeIntervalSince1970];
    [list addObject:entry];
    for (NSString *bundle in JBSRiskyApps())
        if (![bundle isEqualToString:bundleID])
            [list addObject:[NSString stringWithFormat:@"%@|%.0f", bundle, NSDate.date.timeIntervalSince1970]];
    while (list.count > 8) [list removeLastObject];
    JBSSetPrefArray(JBSFavRiskyKey, list);
}
void JBSClearRiskyApp(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableArray *list=[NSMutableArray array];
    for (NSString *bundle in JBSRiskyApps())
        if (![bundle isEqualToString:bundleID])
            [list addObject:[NSString stringWithFormat:@"%@|%.0f", bundle, NSDate.date.timeIntervalSince1970]];
    JBSSetPrefArray(JBSFavRiskyKey, list);
}

/* ---- 原生窗格名单：私有 scene 确实接不上画面的应用 ---- */
NSArray<NSString *> *JBSNativeOnlyApps(void) {
    NSMutableArray<NSString *> *result=[NSMutableArray array];
    for (id item in JBSPrefArray(JBSFavNativeKey))
        if ([item isKindOfClass:NSString.class] && [item length] && ![result containsObject:item])
            [result addObject:item];
    return result;
}
/* 少数应用在私有 scene 里永远画不出界面（实测 contentLayerCount 恒为 0），
 * 第一次就直连系统原生窗格，省得用户先对着黑屏等一轮。
 * 这不是黑名单：只影响"还没记录过"的第一次默认值，用户点「清空兼容性记录」
 * 会写 NativeSeedsMuted 把种子全部停掉，重新尝试放回窗口。 */
static BOOL JBSIsSeededNativeOnly(NSString *bundleID) {
    // 只预置实测永远画不出界面（不是崩桌面）的应用。
    // 抖音、微信这类是"会崩桌面"而不是"画不出来"，要不要放窗口交给用户自己决定，
    // 崩过一次之后由崩溃学习机制自动降级。
    return [bundleID isEqualToString:@"com.meituan.banma.crowdsource"];
}

BOOL JBSIsNativeOnly(NSString *bundleID) {
    if (!bundleID.length) return NO;
    if ([JBSNativeOnlyApps() containsObject:bundleID]) return YES;
    id muted=(__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("NativeSeedsMuted"),
                                                            CFSTR("com.jiboteng.split"));
    if (muted && [muted boolValue]) return NO;
    return JBSIsSeededNativeOnly(bundleID);
}
void JBSMarkNativeOnly(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableArray *list=[JBSNativeOnlyApps() mutableCopy];
    if ([list containsObject:bundleID]) return;
    [list insertObject:bundleID atIndex:0];
    while (list.count > 24) [list removeLastObject];
    JBSSetPrefArray(JBSFavNativeKey, list);
}
void JBSClearNativeOnly(NSString *bundleID) {
    if (!bundleID.length) return;
    NSMutableArray *list=[JBSNativeOnlyApps() mutableCopy];
    if (![list containsObject:bundleID]) return;
    [list removeObject:bundleID];
    JBSSetPrefArray(JBSFavNativeKey, list);
}
/* 0.7.0：上一版把抖音/微信预置成卡片模式，还把它们记进了兼容性记录。
 * 用户明确要求要能小窗，这里做一次性清理，清完写标记不再重复。 */
void JBSResetCompatRecordsOnce(void) {
    Boolean exists = false;
    CFPreferencesGetAppBooleanValue(CFSTR("CompatResetV3"), (__bridge CFStringRef)JBSFavDomain, &exists);
    if (exists) return;
    JBSSetPrefArray(JBSFavNativeKey, @[]);
    JBSSetPrefArray(JBSFavRiskyKey, @[]);
    CFPreferencesSetAppValue((__bridge CFStringRef)JBSFavCrashKey, (__bridge CFPropertyListRef)@{},
                             (__bridge CFStringRef)JBSFavDomain);
    CFPreferencesSetAppValue(CFSTR("CompatResetV3"), (__bridge CFPropertyListRef)@YES,
                             (__bridge CFStringRef)JBSFavDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)JBSFavDomain);
}

void JBSClearAllCompatibilityRecords(void) {
    CFPreferencesSetAppValue((__bridge CFStringRef)JBSFavCrashKey, (__bridge CFPropertyListRef)@{}, CFSTR("com.jiboteng.split"));
    JBSSetPrefArray(JBSFavNativeKey, @[]);
    JBSSetPrefArray(JBSFavRiskyKey, @[]);
    // 用户按"清空"就是要全部重新试：连种子一起停掉。
    CFPreferencesSetAppValue(CFSTR("NativeSeedsMuted"), (__bridge CFPropertyListRef)@YES,
                             CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
}
NSString *JBSPendingStart(void) {
    CFPropertyListRef value=CFPreferencesCopyAppValue((__bridge CFStringRef)JBSFavPendingStartKey,
                                                      (__bridge CFStringRef)JBSFavDomain);
    NSString *result=nil;
    if (value) {
        if (CFGetTypeID(value)==CFStringGetTypeID()) result=[(__bridge NSString *)value copy];
        CFRelease(value);
    }
    return result;
}
void JBSSetPendingStart(NSString *value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)JBSFavPendingStartKey,
                             (__bridge CFStringRef)value,
                             (__bridge CFStringRef)JBSFavDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)JBSFavDomain);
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


#pragma mark - 已安装应用清单（面板 / 选择器共用）

static NSString *JBSLatinInitials(NSString *name) {
    if (!name.length) return @"";
    NSMutableString *latin=[name mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)latin,NULL,kCFStringTransformToLatin,false);
    CFStringTransform((__bridge CFMutableStringRef)latin,NULL,kCFStringTransformStripCombiningMarks,false);
    NSMutableString *initials=[NSMutableString string];
    for (NSString *word in [latin componentsSeparatedByString:@" "]) {
        if (!word.length) continue;
        [initials appendString:[[word substringToIndex:1] lowercaseString]];
    }
    return initials;
}

NSArray<NSDictionary *> *JBSInstalledAppList(void) {
    NSMutableArray *result=[NSMutableArray array];
    Class wsClass=NSClassFromString(@"LSApplicationWorkspace");
    SEL defSel=NSSelectorFromString(@"defaultWorkspace");
    if (!wsClass || ![wsClass respondsToSelector:defSel]) return result;
    id ws=((id(*)(id,SEL))objc_msgSend)(wsClass,defSel);
    SEL allSel=NSSelectorFromString(@"allInstalledApplications");
    if (!ws || ![ws respondsToSelector:allSel]) return result;
    NSArray *all=((id(*)(id,SEL))objc_msgSend)(ws,allSel);
    if (![all isKindOfClass:NSArray.class]) return result;
    SEL bidSel=NSSelectorFromString(@"bundleIdentifier");
    SEL nameSel=NSSelectorFromString(@"localizedName");
    SEL typeSel=NSSelectorFromString(@"applicationType");
    for (id proxy in all) {
        if (![proxy respondsToSelector:bidSel]) continue;
        NSString *bid=((id(*)(id,SEL))objc_msgSend)(proxy,bidSel);
        NSString *name=[proxy respondsToSelector:nameSel]
            ? ((id(*)(id,SEL))objc_msgSend)(proxy,nameSel) : nil;
        if (![bid isKindOfClass:NSString.class] || !bid.length) continue;
        if ([bid isEqualToString:@"com.apple.springboard"]) continue;
        // 系统服务/扩展（CompanionAuthViewService 之类）不是能给用户点的 App，剔掉。
        if ([bid rangeOfString:@"ViewService"].location != NSNotFound ||
            [bid rangeOfString:@"Service"].location != NSNotFound ||
            [bid rangeOfString:@".Helper"].location != NSNotFound) continue;
        if ([proxy respondsToSelector:typeSel]) {
            NSString *type=((id(*)(id,SEL))objc_msgSend)(proxy,typeSel);
            if ([type isKindOfClass:NSString.class] && type.length &&
                ![type isEqualToString:@"User"] && ![type isEqualToString:@"System"]) continue;
        }
        if (![name isKindOfClass:NSString.class] || !name.length) name=bid;
        [result addObject:[@{@"id":bid,@"name":name,@"proxy":proxy,
                            @"initials":JBSLatinInitials(name)} mutableCopy]];
    }
    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return result;
}

static UIImage *JBSBundleIconImage(NSDictionary *app) {
    id proxy=app[@"proxy"];
    SEL urlSel=NSSelectorFromString(@"bundleURL");
    if (!proxy || ![proxy respondsToSelector:urlSel]) return nil;
    id url=((id(*)(id,SEL))objc_msgSend)(proxy,urlSel);
    if (![url isKindOfClass:NSURL.class]) return nil;
    NSDictionary *info=[NSDictionary dictionaryWithContentsOfURL:[(NSURL *)url URLByAppendingPathComponent:@"Info.plist"]];
    NSMutableArray *names=[NSMutableArray array];
    id icons=info[@"CFBundleIcons"];
    if ([icons isKindOfClass:NSDictionary.class]) {
        id primary=icons[@"CFBundlePrimaryIcon"];
        if ([primary isKindOfClass:NSDictionary.class]) {
            id files=primary[@"CFBundleIconFiles"];
            if ([files isKindOfClass:NSArray.class]) [names addObjectsFromArray:files];
        }
    }
    id flat=info[@"CFBundleIconFiles"];
    if (!names.count && [flat isKindOfClass:NSArray.class]) [names addObjectsFromArray:flat];
    for (NSString *raw in [names reverseObjectEnumerator]) {
        if (![raw isKindOfClass:NSString.class] || !raw.length) continue;
        NSString *base=[raw stringByDeletingPathExtension];
        for (NSString *suffix in @[@"@3x",@"@2x",@""]) {
            NSString *file=[(NSURL *)url URLByAppendingPathComponent:[base stringByAppendingString:[suffix stringByAppendingString:@".png"]]].path;
            UIImage *image=file.length ? [UIImage imageWithContentsOfFile:file] : nil;
            if (image) return image;
        }
    }
    return nil;
}

UIImage *JBSAppIconForApp(NSDictionary *app) {
    NSString *bid=app[@"id"];
    if (![bid isKindOfClass:NSString.class] || !bid.length) return nil;
    SEL sel=NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImage respondsToSelector:sel]) {
        for (int format=2;format>=0;--format) {
            UIImage *image=((id(*)(id,SEL,id,int,double))objc_msgSend)((id)UIImage.class,sel,bid,format,3.0);
            if ([image isKindOfClass:UIImage.class]) return image;
        }
    }
    UIImage *packed=JBSBundleIconImage(app);
    if (packed) return packed;
    id proxy=app[@"proxy"];
    SEL dataSel=NSSelectorFromString(@"iconDataForVariant:");
    if (proxy && [proxy respondsToSelector:dataSel]) {
        for (int v=2;v>=0;--v) {
            NSData *data=((id(*)(id,SEL,int))objc_msgSend)(proxy,dataSel,v);
            if (![data isKindOfClass:NSData.class] || !data.length) continue;
            UIImage *image=[UIImage imageWithData:data];
            if (image) return image;
        }
    }
    return nil;
}

UIImage *JBSLetterIconImage(NSString *name) {
    CGSize size=CGSizeMake(40,40);
    UIGraphicsBeginImageContextWithOptions(size,NO,0);
    [[UIColor systemIndigoColor] setFill];
    [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0,0,40,40) cornerRadius:10] fill];
    NSString *letter=name.length ? [name substringToIndex:1] : @"?";
    NSDictionary *attrs=@{NSFontAttributeName:[UIFont boldSystemFontOfSize:18],
                          NSForegroundColorAttributeName:UIColor.whiteColor};
    CGSize ts=[letter sizeWithAttributes:attrs];
    [letter drawAtPoint:CGPointMake((size.width-ts.width)/2,(size.height-ts.height)/2) withAttributes:attrs];
    UIImage *image=UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return image;
}
