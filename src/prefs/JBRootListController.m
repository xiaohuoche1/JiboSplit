//
//  JBRootListController.m
//  季伯分屏 · PreferenceBundle 主控制器
//
//  Root.plist 负责分组标题和说明；「打开面板时默认选中」「面板每行显示几个应用」
//  这两组单选，PSRadioGroupSpecifier 在这台机器的 Preferences 里只画出空卡片，
//  所以这里改成自己拼 PSSpecifier（PSButtonCell），选中的那一行前面打 ✓。
//

#import <UIKit/UIKit.h>
#import <objc/message.h>

#define JB_PREFS_DOMAIN CFSTR("com.jiboteng.split")

@interface PSSpecifier : NSObject
+ (id)preferenceSpecifierNamed:(NSString *)name
                        target:(id)target
                           set:(SEL)set
                           get:(SEL)get
                        detail:(Class)detail
                          cell:(NSInteger)cell
                          edit:(Class)edit;
- (id)propertyForKey:(NSString *)key;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (void)reloadSpecifiers;
@end

@interface JBRootListController : PSListController {
    NSArray *_jbCache;
}
@end

@implementation JBRootListController

static PSSpecifier *JBNewSpec(NSString *name, id target, SEL action, NSInteger cell) {
    id (*fn)(id, SEL, NSString *, id, SEL, SEL, Class, NSInteger, Class) =
        (id (*)(id, SEL, NSString *, id, SEL, SEL, Class, NSInteger, Class))objc_msgSend;
    PSSpecifier *sp = (PSSpecifier *)fn(NSClassFromString(@"PSSpecifier"),
               @selector(preferenceSpecifierNamed:target:set:get:detail:cell:edit:),
               name, target, (SEL)0, (SEL)0, Nil, cell, Nil);
    if (action) [sp setProperty:NSStringFromSelector(action) forKey:@"action"];
    return sp;
}

static id JBReadPref(NSString *key, id fallback) {
    id v = (__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key, JB_PREFS_DOMAIN);
    return v ?: fallback;
}

static void JBWritePref(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key,
                             (__bridge CFPropertyListRef)value, JB_PREFS_DOMAIN);
    CFPreferencesAppSynchronize(JB_PREFS_DOMAIN);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.jiboteng.split/changed"), NULL, NULL, true);
}

- (NSArray *)jbRowsForKey:(NSString *)key titles:(NSArray *)titles values:(NSArray *)values {
    NSMutableArray *rows = [NSMutableArray array];
    id cur = JBReadPref(key, nil);
    NSString *curText = cur ? [cur description] : nil;
    for (NSUInteger i = 0; i < titles.count && i < values.count; i++) {
        BOOL on = curText && [curText isEqualToString:[values[i] description]];
        NSString *label = on ? [@"✓ " stringByAppendingString:titles[i]] : titles[i];
        PSSpecifier *sp = JBNewSpec(label, self, @selector(jbPick:), 13 /* PSButtonCell */);
        [sp setProperty:key forKey:@"jbKey"];
        [sp setProperty:values[i] forKey:@"jbValue"];
        [rows addObject:sp];
    }
    return rows;
}

- (NSArray *)specifiers {
    if (_jbCache) return _jbCache;
    NSArray *loaded = [self loadSpecifiersFromPlistName:@"Root" target:self];
    if (![loaded isKindOfClass:[NSArray class]] || !loaded.count) return loaded;

    NSMutableArray *out = [NSMutableArray array];
    for (id raw in loaded) {
        PSSpecifier *sp = (PSSpecifier *)raw;
        NSString *cellType = [sp propertyForKey:@"cell"];
        if ([cellType isEqualToString:@"PSRadioGroupSpecifier"]) {
            NSString *key = [sp propertyForKey:@"key"];
            NSArray *titles = [sp propertyForKey:@"validTitles"];
            NSArray *values = [sp propertyForKey:@"validValues"];
            if (!titles.count || titles.count != values.count) {
                // 兼容旧写法
                titles = [sp propertyForKey:@"titles"] ?: @[];
                values = [sp propertyForKey:@"values"] ?: @[];
            }
            if (key.length && titles.count == values.count && titles.count) {
                [out addObjectsFromArray:[self jbRowsForKey:key titles:titles values:values]];
                continue;
            }
        }
        [out addObject:raw];
    }
    _jbCache = out;
    return out;
}

- (void)jbPick:(PSSpecifier *)sp {
    NSString *key = [sp propertyForKey:@"jbKey"];
    id value = [sp propertyForKey:@"jbValue"];
    if (!key.length) return;
    JBWritePref(key, value);
    _jbCache = nil;
    [self reloadSpecifiers];
}

@end
