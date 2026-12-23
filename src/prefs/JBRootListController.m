//
//  JBRootListController.m
//  季伯分屏 · PreferenceBundle 主控制器（0.4.8）
//
//  这一版把「单选」从 PSRadioGroupSpecifier / PSLinkListCell 换成
//  PSButtonCell 行 + ✓ 标记：点哪行就把该值写进偏好域并刷新，天然互斥，
//  没有二级页、没有开关互相打架。开关只留给真正的布尔项。
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#include <notify.h>

// ---- Preferences 私有类的最小声明（宿主里由 Preferences.framework 提供）----
@interface PSSpecifier : NSObject
+ (instancetype)preferenceSpecifierNamed:(NSString *)name
                                  target:(id)target
                                     set:(SEL)set
                                     get:(SEL)get
                                  detail:(Class)detail
                                    cell:(NSString *)cell
                                    edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
- (id)propertyForKey:(NSString *)key;
- (void)setButtonAction:(SEL)action;
- (void)setName:(NSString *)name;
- (NSString *)name;
@end

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
- (void)reloadSpecifiers;
- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier;
- (id)readPreferenceValue:(PSSpecifier *)specifier;
@end

// 注意：PSGroupCell / PSButtonCell 这些「cell 常量」在 Preferences 里不是导出符号，
// 直接 extern 引用会在 dlopen 时报 symbol not found in flat namespace。这里用同值字符串，
// 宿主按字符串值匹配 cell 类。
static NSString *const kCellGroup  = @"PSGroupCell";
static NSString *const kCellSwitch = @"PSSwitchCell";
static NSString *const kCellButton = @"PSButtonCell";
static NSString *const kCellSlider = @"PSSliderCell";
static NSString *const kCellText   = @"PSEditTextCell";

static NSString *const kDom = @"com.jiboteng.split";
static NSString *const kLogPath = @"/var/mobile/Library/JiboSplit/trace.log";

static id JBRead(NSString *key) {
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDom);
    return (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                           (__bridge CFStringRef)kDom);
}

static void JBWrite(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFTypeRef)value,
                             (__bridge CFStringRef)kDom);
    CFPreferencesAppSynchronize((__bridge CFStringRef)kDom);
}

static void JBChanged(void) {
    notify_post("com.jiboteng.split/changed");
}

static NSInteger JBInt(NSString *key, NSInteger def) {
    id v = JBRead(key);
    return v ? [v integerValue] : def;
}

static NSString *JBString(NSString *key, NSString *def) {
    id v = JBRead(key);
    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
    return def;
}


@interface JBRootListController : PSListController
@end

@implementation JBRootListController

#pragma mark - 造行

- (PSSpecifier *)jbGroup:(NSString *)title footer:(NSString *)footer {
    PSSpecifier *g = [PSSpecifier preferenceSpecifierNamed:title target:nil set:nil get:nil
                                                    detail:nil cell:kCellGroup edit:nil];
    if (footer.length) [g setProperty:footer forKey:@"footerText"];
    return g;
}

- (PSSpecifier *)jbSwitch:(NSString *)name key:(NSString *)key def:(BOOL)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil cell:kCellSwitch edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kDom forKey:@"defaults"];
    [s setProperty:@(def) forKey:@"default"];
    return s;
}

- (PSSpecifier *)jbSlider:(NSString *)name key:(NSString *)key min:(double)mn max:(double)mx def:(double)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil cell:kCellSlider edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kDom forKey:@"defaults"];
    [s setProperty:@(def) forKey:@"default"];
    [s setProperty:@(mn) forKey:@"min"];
    [s setProperty:@(mx) forKey:@"max"];
    return s;
}

- (PSSpecifier *)jbText:(NSString *)name key:(NSString *)key def:(NSString *)def {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil cell:kCellText edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kDom forKey:@"defaults"];
    [s setProperty:def forKey:@"default"];
    return s;
}

// 选择行：整行就是按钮，点一下即选中，选中的行前面带 ✓
- (PSSpecifier *)jbChoice:(NSString *)name value:(NSString *)value action:(SEL)action {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self set:nil get:nil
                                                    detail:nil cell:kCellButton edit:nil];
    if ([s respondsToSelector:@selector(setButtonAction:)]) [s setButtonAction:action];
    else [s setProperty:NSStringFromSelector(action) forKey:@"action"];
    [s setProperty:@YES forKey:@"enabled"];
    [s setProperty:value forKey:@"jbValue"];
    [s setProperty:name forKey:@"jbBaseName"];
    return s;
}

- (PSSpecifier *)jbButton:(NSString *)name action:(SEL)action {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self set:nil get:nil
                                                    detail:nil cell:kCellButton edit:nil];
    if ([s respondsToSelector:@selector(setButtonAction:)]) [s setButtonAction:action];
    else [s setProperty:NSStringFromSelector(action) forKey:@"action"];
    [s setProperty:@YES forKey:@"enabled"];
    return s;
}

// 只读状态灯：灰开关，只显示不写
- (PSSpecifier *)jbLamp:(NSString *)name key:(NSString *)key {
    PSSpecifier *s = [PSSpecifier preferenceSpecifierNamed:name target:self
                                                       set:@selector(setPreferenceValue:specifier:)
                                                       get:@selector(readPreferenceValue:)
                                                    detail:nil cell:kCellSwitch edit:nil];
    [s setProperty:key forKey:@"key"];
    [s setProperty:kDom forKey:@"defaults"];
    [s setProperty:@NO forKey:@"default"];
    [s setProperty:@NO forKey:@"enabled"];
    return s;
}

- (NSString *)jbLogTail {
    NSError *err = nil;
    NSString *all = [NSString stringWithContentsOfFile:kLogPath encoding:NSUTF8StringEncoding error:&err];
    if (!all.length) return @"读不到 trace.log（可能还没跑过）";
    NSArray *lines = [all componentsSeparatedByString:@"\n"];
    NSMutableArray *keep = [NSMutableArray array];
    for (NSString *l in [lines reverseObjectEnumerator]) {
        if (!l.length) continue;
        [keep insertObject:l atIndex:0];
        if (keep.count >= 6) break;
    }
    NSString *tail = [keep componentsJoinedByString:@"\n"];
    if (tail.length > 700) tail = [tail substringFromIndex:tail.length - 700];
    return tail;
}

- (NSArray *)jbBuildSpecifiers {
    NSMutableArray *arr = [NSMutableArray array];

    [arr addObject:[self jbGroup:@"季伯分屏 · 0.4.8" footer:nil]];
    [arr addObject:[self jbSwitch:@"启用" key:@"Enabled" def:YES]];
    [arr addObject:[self jbSwitch:@"显示边缘短柄" key:@"ShowHandle" def:YES]];
    [arr addObject:[self jbSwitch:@"边缘向内轻扫呼出" key:@"SweepEdge" def:YES]];
    [arr addObject:[self jbSwitch:@"短柄放在右边缘（长按短柄也能切）" key:@"HandleRight" def:YES]];

    [arr addObject:[self jbGroup:@"打开面板时默认选中"
                          footer:@"只能选一个：点哪一行就设为默认，另外两个自动取消（面板里临时点别的卡片只对这一次生效）。"]];
    [arr addObject:[self jbChoice:@"上下分屏" value:@"split" action:@selector(jbPickMode:)]];
    [arr addObject:[self jbChoice:@"悬浮小窗" value:@"float" action:@selector(jbPickMode:)]];
    [arr addObject:[self jbChoice:@"全屏打开" value:@"full" action:@selector(jbPickMode:)]];

    [arr addObject:[self jbGroup:@"面板每行显示几个应用"
                          footer:@"1 个就是原来的横排列表；网格模式图标在上、名字在下，右上角小星可收藏。"]];
    for (NSInteger i = 1; i <= 5; i++) {
        NSString *nm = (i == 1) ? @"每行 1 个（横排列表）" : [NSString stringWithFormat:@"每行 %ld 个", (long)i];
        [arr addObject:[self jbChoice:nm value:[NSString stringWithFormat:@"%ld", (long)i]
                               action:@selector(jbPickColumns:)]];
    }

    [arr addObject:[self jbGroup:@"短柄外观"
                          footer:@"长度 40–220；颜色填 6 位十六进制（不带 #）；透明度 0.15–1。改完立刻生效。"]];
    [arr addObject:[self jbSlider:@"短柄长度" key:@"HandleLength" min:40 max:220 def:68]];
    [arr addObject:[self jbText:@"颜色" key:@"HandleColor" def:@"111111"]];
    [arr addObject:[self jbText:@"透明度" key:@"HandleAlpha" def:@"0.55"]];

    [arr addObject:[self jbGroup:@"短柄看不见时"
                          footer:@"点一下就把位置挪回屏幕中间、透明度提到 0.9、开关全打开，SpringBoard 会立刻重建短柄。"]];
    [arr addObject:[self jbButton:@"重置短柄（居中 / 更明显 / 打开）" action:@selector(jbResetHandle:)]];

    [arr addObject:[self jbGroup:@"加载状态（灰开关只看状态）" footer:[self jbLogTail]]];
    [arr addObject:[self jbLamp:@"已注入" key:@"JBAlive"]];
    [arr addObject:[self jbLamp:@"短柄已建窗" key:@"JBWindowOK"]];
    [arr addObject:[self jbLamp:@"短柄在屏幕上" key:@"JBHandleShown"]];
    [arr addObject:[self jbButton:@"刷新这一页" action:@selector(jbReload:)]];
    return arr;
}

#pragma mark - 列表

- (NSArray *)specifiers {
    NSArray *s = [super specifiers];
    if (![s isKindOfClass:[NSArray class]] || s.count == 0) {
        s = [self jbBuildSpecifiers];
        [self setSpecifiers:s];
    }
    return s;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self jbSyncChoiceLabels];
}

// 把 ✓ 挪到当前选中的那一行
- (void)jbSyncChoiceLabels {
    NSString *modeKey = JBString(@"DefaultMode", @"float");
    NSInteger cols = JBInt(@"Columns", 4);
    for (PSSpecifier *s in [self specifiers]) {
        NSString *val = [s propertyForKey:@"jbValue"];
        NSString *base = [s propertyForKey:@"jbBaseName"];
        if (!val.length || !base.length) continue;
        BOOL on = NO;
        if ([val isEqualToString:@"split"] || [val isEqualToString:@"float"] || [val isEqualToString:@"full"]) {
            on = [val isEqualToString:modeKey];
        } else {
            on = ([val integerValue] == cols);
        }
        if (![s respondsToSelector:@selector(setName:)]) continue;
        [s setName:on ? [@"✓ " stringByAppendingString:base] : base];
    }
}

#pragma mark - 动作

- (void)jbPickMode:(PSSpecifier *)spec {
    NSString *val = [spec propertyForKey:@"jbValue"];
    if (!val.length) return;
    JBWrite(@"DefaultMode", val);
    JBWrite(@"ModeSplit", @([val isEqualToString:@"split"]));
    JBWrite(@"ModeFloat", @([val isEqualToString:@"float"]));
    JBWrite(@"ModeFull", @([val isEqualToString:@"full"]));
    JBChanged();
    [self jbSyncChoiceLabels];
    [self reloadSpecifiers];
}

- (void)jbPickColumns:(PSSpecifier *)spec {
    NSInteger v = [[spec propertyForKey:@"jbValue"] integerValue];
    if (v < 1 || v > 5) return;
    JBWrite(@"Columns", @(v));
    JBChanged();
    [self jbSyncChoiceLabels];
    [self reloadSpecifiers];
}

- (void)jbResetHandle:(PSSpecifier *)spec {
    JBWrite(@"Enabled", @YES);
    JBWrite(@"ShowHandle", @YES);
    JBWrite(@"HandleYSet", @YES);
    JBWrite(@"HandleY", @0.5);
    JBWrite(@"HandleLength", @68);
    JBWrite(@"HandleColor", @"111111");
    JBWrite(@"HandleAlpha", @0.9);
    JBWrite(@"JBHealVer", @"");
    JBChanged();
    [self reloadSpecifiers];
}

- (void)jbReload:(PSSpecifier *)spec {
    [self reloadSpecifiers];
}

@end
