// 季伯分屏 0.1.0
// 界面是我自己的（侧边短柄 + 面板 + 三模式 + 分类），
// 但「怎么把 App 浮起来 / 怎么上下分屏」全部直接调 src/grace 里那套已验证的实现，
// 不自己再写一遍 sceneView 那一层。
//
// 接入点（都在 grace 里）：
//   gsOpenFloatWindow(CGPoint, bundleId, done)  → 悬浮小窗
//   gsLaunchSplitApp(bundleId, 0)               → 上下分屏
//   gsOpenApplication(bundleId)                 → 全屏打开
//   gsCloseBundle(bundleId)                     → 关掉某一个
//   gsItemsByBundle                             → 当前所有浮窗

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdarg.h>
#include <signal.h>
#include <unistd.h>
#import "grace/GraceSplit.h"

#define JBColorBlue  [UIColor colorWithRed:0.13 green:0.42 blue:1.00 alpha:1]
#define JBColorBg    [UIColor colorWithRed:0.96 green:0.96 blue:0.98 alpha:1]
#define JBColorCard  [UIColor whiteColor]
#define JBColorText  [UIColor colorWithRed:0.10 green:0.10 blue:0.12 alpha:1]
#define JBColorSub   [UIColor colorWithRed:0.45 green:0.45 blue:0.50 alpha:1]

static NSString *const JBDomain = @"com.jiboteng.split";

static BOOL JBBool(NSString *key, BOOL def) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)JBDomain);
    if (!v) return def;
    BOOL r = [(__bridge id)v boolValue];
    CFRelease(v);
    return r;
}

static NSString *JBString(NSString *key, NSString *def) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)JBDomain);
    if (!v) return def;
    NSString *r = [(__bridge id)v copy];
    CFRelease(v);
    return r;
}

static void JBSetObject(NSString *key, id value) {
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)value,
                             (__bridge CFStringRef)JBDomain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)JBDomain);
}


static double JBStringFloat(NSString *key);
static void JBHandlePrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef userInfo);
static double clampd(double v, double lo, double hi) { return v < lo ? lo : (v > hi ? hi : v); }
static double JBStringFloat(NSString *key) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)JBDomain);
    if (!v) return 0;
    double r = [(__bridge id)v doubleValue];
    CFRelease(v);
    return r;
}

static NSInteger JBInt(NSString *key, NSInteger def) {
    CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key, (__bridge CFStringRef)JBDomain);
    if (!v) return def;
    NSInteger r = [(__bridge id)v integerValue];
    CFRelease(v);
    return r;
}

static void JBLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *dir = @"/var/mobile/Library/JiboSplit";
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [dir stringByAppendingPathComponent:@"trace.log"];
    NSString *line = [NSString stringWithFormat:@"UI %@\n", body];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!fh) {
        [line writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        return;
    }
    @try {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    } @finally {
        [fh closeFile];
    }
}

#pragma mark - 应用清单

@interface JBApp : NSObject
@property (nonatomic, copy) NSString *bundleId;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) UIImage *icon;
@end

@implementation JBApp
@end

static NSArray *JBLoadApps(void) {
    NSMutableArray *out = [NSMutableArray array];
    Class wsClass = NSClassFromString(@"LSApplicationWorkspace");
    id ws = [wsClass respondsToSelector:@selector(defaultWorkspace)]
        ? [wsClass performSelector:@selector(defaultWorkspace)] : nil;
    NSArray *all = [ws respondsToSelector:@selector(allInstalledApplications)]
        ? [ws performSelector:@selector(allInstalledApplications)] : nil;
    for (id proxy in all) {
        NSString *bid = [proxy respondsToSelector:@selector(applicationIdentifier)]
            ? [proxy performSelector:@selector(applicationIdentifier)] : nil;
        if (!bid.length) continue;
        BOOL system = NO;
        if ([proxy respondsToSelector:@selector(applicationType)]) {
            id type = [proxy performSelector:@selector(applicationType)];
            NSString *desc = [type respondsToSelector:@selector(description)] ? [type description] : @"";
            if ([desc rangeOfString:@"System"].location != NSNotFound) system = YES;
        }
        if (system) continue;
        JBApp *a = [JBApp new];
        a.bundleId = bid;
        NSString *name = [proxy respondsToSelector:@selector(localizedName)]
            ? [proxy performSelector:@selector(localizedName)] : nil;
        a.name = name.length ? name : bid;
        a.icon = gsAppIcon(bid);
        [out addObject:a];
    }
    [out sortUsingComparator:^NSComparisonResult(JBApp *a, JBApp *b) {
        return [a.name localizedStandardCompare:b.name];
    }];
    return out;
}

#pragma mark - 短柄

@interface JBHandle : UIView
@end

@implementation JBHandle
@end

#pragma mark - 面板

@interface JBPanel : UIView <UITextFieldDelegate>
@property (nonatomic, strong) UIView *dim;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIScrollView *list;
@property (nonatomic, strong) UITextField *search;
@property (nonatomic, strong) UIButton *searchButton;

@property (nonatomic, strong) NSArray *apps;
@property (nonatomic, strong) NSMutableSet *starred;
@property (nonatomic, strong) NSMutableDictionary *categories;   // bid -> @"work"/@"life"
@property (nonatomic, copy) NSString *mode;                       // float / split / full
@property (nonatomic, copy) NSString *tab;                        // star / work / life / all
@property (nonatomic, copy) NSString *filter;

@property (nonatomic) BOOL searchShown;
@property (nonatomic, strong) UIView *tabBg;
@property (nonatomic, strong) UILabel *subLabel;
@property (nonatomic, strong) NSMutableArray *modeCards;
@property (nonatomic, strong) NSMutableArray *tabButtons;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, weak) UIWindow *keyRestore;
@end

@implementation JBPanel

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (!self) return nil;
    NSString *dm = JBString(@"DefaultMode", @"float");
    self.mode = (dm.length ? dm : @"float");
    self.tab = @"all";
    self.filter = nil;
    NSArray *s = JBString(@"Starred", nil) ? [[JBString(@"Starred", nil) componentsSeparatedByString:@","] mutableCopy] : [NSMutableArray array];
    self.starred = [NSMutableSet setWithArray:s];
    NSDictionary *cat = nil;
    id raw = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("Categories"), (__bridge CFStringRef)JBDomain);
    if ([raw isKindOfClass:[NSDictionary class]]) cat = raw;
    self.categories = cat ? [cat mutableCopy] : [NSMutableDictionary dictionary];
    return self;
}

- (void)build {
    self.backgroundColor = UIColor.clearColor;

    // 压暗底
    UIView *dim = [[UIView alloc] initWithFrame:self.bounds];
    dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.28];
    dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)]];
    [self addSubview:dim];
    self.dim = dim;

    CGFloat w = self.bounds.size.width - 16;
    CGFloat h = MIN(self.bounds.size.height * 0.86, 780);
    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(8, self.bounds.size.height - h, w, h)];
    card.backgroundColor = JBColorBg;
    card.layer.cornerRadius = 28;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    card.clipsToBounds = YES;
    [self addSubview:card];
    self.card = card;

    // 顶部小横条
    UIView *grab = [[UIView alloc] initWithFrame:CGRectMake((w - 36) / 2, 8, 36, 5)];
    grab.backgroundColor = [UIColor colorWithWhite:0.78 alpha:1];
    grab.layer.cornerRadius = 2.5;
    [card addSubview:grab];

    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(20, 26, w - 200, 36)];
    title.text = @"季伯分屏";
    title.font = [UIFont systemFontOfSize:27 weight:UIFontWeightBold];
    title.textColor = JBColorText;
    [card addSubview:title];

    UILabel *sub = [[UILabel alloc] initWithFrame:CGRectMake(20, 64, w - 40, 20)];
    sub.text = @"选一个应用，以小窗浮在桌面上";
    sub.font = [UIFont systemFontOfSize:14];
    sub.textColor = JBColorSub;
    [card addSubview:sub];
    self.subLabel = sub;

    // 右上三个胶囊按钮
    CGFloat bx = w - 20;
    NSArray *names = @[@"✕", @"结束", @"搜索"];
    NSArray *sels = @[@"dismiss", @"endAll", @"toggleSearch"];
    for (NSInteger i = 0; i < 3; i++) {
        NSString *t = names[i];
        CGSize ts = [t sizeWithAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:14 weight:UIFontWeightMedium]}];
        CGFloat bw = MAX(38, ts.width + 26);
        UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
        b.frame = CGRectMake(bx - bw, 18, bw, 34);
        b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.9];
        b.layer.cornerRadius = 17;
        [b setTitle:t forState:UIControlStateNormal];
        [b setTitleColor:(i == 1 ? [UIColor colorWithRed:0.95 green:0.33 blue:0.30 alpha:1] : JBColorBlue)
                forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        [b addTarget:self action:NSSelectorFromString(sels[i]) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:b];
        bx -= (bw + 8);
        if (i == 2) self.searchButton = b;
    }

    // 搜索框（默认隐藏）
    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectMake(20, 58, w - 40, 36)];
    tf.backgroundColor = [UIColor colorWithWhite:1 alpha:0.95];
    tf.layer.cornerRadius = 12;
    tf.placeholder = @"搜索应用";
    tf.font = [UIFont systemFontOfSize:14];
    tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 36)];
    tf.leftViewMode = UITextFieldViewModeAlways;
    tf.delegate = self;
    tf.hidden = YES;
    tf.returnKeyType = UIReturnKeySearch;
    [tf addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
    [card addSubview:tf];
    self.search = tf;

    // 三模式
    CGFloat top = 108;
    CGFloat gap = 10;
    CGFloat cw = (w - 40 - gap * 2) / 3;
    NSArray *titles = @[@"上下分屏", @"悬浮小窗", @"全屏打开"];
    NSArray *descs = @[@"两边对照", @"随手打开", @"整个屏幕"];
    NSArray *icons = @[@"rectangle.split.2x1", @"rectangle.on.rectangle", @"arrow.up.right"];
    NSArray *modes = @[@"split", @"float", @"full"];
    self.modeCards = [NSMutableArray array];
    for (NSInteger i = 0; i < 3; i++) {
        UIView *c = [[UIView alloc] initWithFrame:CGRectMake(20 + i * (cw + gap), top, cw, 118)];
        c.backgroundColor = JBColorCard;
        c.layer.cornerRadius = 20;
        c.layer.cornerCurve = kCACornerCurveContinuous;
        c.tag = 400 + i;
        [c addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(modeTapped:)]];
        [card addSubview:c];

        UIImageView *iv = [[UIImageView alloc] initWithFrame:CGRectMake((cw - 34) / 2, 18, 34, 34)];
        iv.image = [UIImage systemImageNamed:icons[i]];
        iv.tintColor = JBColorText;
        iv.contentMode = UIViewContentModeScaleAspectFit;
        iv.tag = 401;
        iv.userInteractionEnabled = NO;
        [c addSubview:iv];

        UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(0, 60, cw, 22)];
        t.text = titles[i];
        t.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        t.textAlignment = NSTextAlignmentCenter;
        t.textColor = JBColorText;
        [c addSubview:t];

        UILabel *d = [[UILabel alloc] initWithFrame:CGRectMake(0, 84, cw, 18)];
        d.text = descs[i];
        d.font = [UIFont systemFontOfSize:11.5];
        d.textAlignment = NSTextAlignmentCenter;
        d.textColor = JBColorSub;
        [c addSubview:d];

        objc_setAssociatedObject(c, "mode", modes[i], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self.modeCards addObject:c];
    }

    // 分类
    CGFloat tabY = top + 118 + 14;
    UIView *tabBg = [[UIView alloc] initWithFrame:CGRectMake(20, tabY, w - 40, 42)];
    tabBg.backgroundColor = [UIColor colorWithWhite:0.90 alpha:1];
    tabBg.layer.cornerRadius = 21;
    [card addSubview:tabBg];
    self.tabBg = tabBg;

    NSArray *tabNames = @[@"常用", @"工作", @"生活", @"全部"];
    NSArray *tabKeys = @[@"star", @"work", @"life", @"all"];
    CGFloat tw = (w - 40 - 8) / 4;
    self.tabButtons = [NSMutableArray array];
    for (NSInteger i = 0; i < 4; i++) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(4 + i * tw, 4, tw, 34);
        b.layer.cornerRadius = 17;
        [b setTitle:tabNames[i] forState:UIControlStateNormal];
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
        [b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(b, "tab", tabKeys[i], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [tabBg addSubview:b];
        [self.tabButtons addObject:b];
    }

    // 列表
    CGFloat listY = tabY + 42 + 10;
    UIScrollView *list = [[UIScrollView alloc] initWithFrame:CGRectMake(0, listY, w, h - listY - 44)];
    list.alwaysBounceVertical = YES;
    list.showsVerticalScrollIndicator = NO;
    [card addSubview:list];
    self.list = list;

    UILabel *hint = [[UILabel alloc] initWithFrame:CGRectMake(0, h - 34, w, 20)];
    hint.text = @"点应用直接开始 · 点四周收起";
    hint.font = [UIFont systemFontOfSize:11.5];
    hint.textColor = [UIColor colorWithWhite:0.62 alpha:1];
    hint.textAlignment = NSTextAlignmentCenter;
    [card addSubview:hint];
    self.hint = hint;

    [self reload];
    [self refreshModeCards];
    [self refreshTabs];
}

#pragma mark 数据

- (void)reload {
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        NSArray *apps = JBLoadApps();
        dispatch_async(dispatch_get_main_queue(), ^{
            self.apps = apps;
            JBLog(@"应用 %lu 个", (unsigned long)apps.count);
            [self buildRows];
        });
    });
}

- (NSArray *)visibleApps {
    NSMutableArray *out = [NSMutableArray array];
    for (JBApp *a in self.apps) {
        if (self.filter.length) {
            if ([a.name rangeOfString:self.filter options:NSCaseInsensitiveSearch].location == NSNotFound &&
                [a.bundleId rangeOfString:self.filter options:NSCaseInsensitiveSearch].location == NSNotFound) continue;
        }
        if ([self.tab isEqualToString:@"star"] && ![self.starred containsObject:a.bundleId]) continue;
        if ([self.tab isEqualToString:@"work"] && ![self.categories[a.bundleId] isEqualToString:@"work"]) continue;
        if ([self.tab isEqualToString:@"life"] && ![self.categories[a.bundleId] isEqualToString:@"life"]) continue;
        [out addObject:a];
    }
    return out;
}

- (NSInteger)columns {
    NSInteger c = JBInt(@"Columns", 4);
    if (c < 1) c = 1;
    if (c > 5) c = 5;
    return c;
}

- (void)buildRows {
    for (UIView *v in self.list.subviews) [v removeFromSuperview];
    NSArray *apps = [self visibleApps];
    CGFloat w = self.list.bounds.size.width;
    NSInteger cols = [self columns];
    if (cols <= 1) {
        [self buildListRows:apps width:w];
    } else {
        [self buildGridRows:apps width:w cols:cols];
    }
    if (!apps.count) {
        UILabel *empty = [[UILabel alloc] initWithFrame:CGRectMake(20, 30, w - 40, 60)];
        empty.text = ([self.tab isEqualToString:@"all"] ? @"没有可列出的应用" : @"这个分类还没有应用\n长按列表里的应用可以归类");
        empty.numberOfLines = 2;
        empty.textAlignment = NSTextAlignmentCenter;
        empty.font = [UIFont systemFontOfSize:13];
        empty.textColor = JBColorSub;
        [self.list addSubview:empty];
    }
}

- (void)buildListRows:(NSArray *)apps width:(CGFloat)w {
    CGFloat rowH = 62;
    CGFloat gap = 8;
    CGFloat y = 2;
    NSInteger idx = 0;
    for (JBApp *a in apps) {
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(20, y, w - 40, rowH)];
        row.backgroundColor = [UIColor colorWithWhite:1 alpha:0.92];
        row.layer.cornerRadius = 18;
        row.layer.cornerCurve = kCACornerCurveContinuous;
        row.tag = 900 + idx;
        [row addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(rowTapped:)]];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(rowLongPressed:)];
        lp.minimumPressDuration = 0.5;
        [row addGestureRecognizer:lp];
        objc_setAssociatedObject(row, "bid", a.bundleId, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        UIImageView *icon = [[UIImageView alloc] initWithImage:a.icon];
        icon.frame = CGRectMake(14, (rowH - 38) / 2, 38, 38);
        icon.layer.cornerRadius = 9;
        icon.clipsToBounds = YES;
        icon.userInteractionEnabled = NO;
        [row addSubview:icon];

        UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(64, 0, w - 40 - 64 - 56, rowH)];
        name.text = a.name;
        name.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
        name.textColor = JBColorText;
        name.userInteractionEnabled = NO;
        [row addSubview:name];

        UIButton *star = [UIButton buttonWithType:UIButtonTypeCustom];
        star.frame = CGRectMake(w - 40 - 52, (rowH - 36) / 2, 36, 36);
        BOOL on = [self.starred containsObject:a.bundleId];
        [star setImage:[UIImage systemImageNamed:on ? @"star.fill" : @"star"]
              forState:UIControlStateNormal];
        star.tintColor = on ? JBColorBlue : [UIColor colorWithWhite:0.80 alpha:1];
        [star addTarget:self action:@selector(starTapped:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(star, "bid", a.bundleId, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [row addSubview:star];

        [self.list addSubview:row];
        y += rowH + gap;
        idx++;
    }
    self.list.contentSize = CGSizeMake(w, MAX(y, self.list.bounds.size.height));
}

- (void)buildGridRows:(NSArray *)apps width:(CGFloat)w cols:(NSInteger)cols {
    CGFloat gap = 10;
    CGFloat side = 14;
    CGFloat cw = (w - side * 2 - gap * (cols - 1)) / cols;
    CGFloat iconSide = MIN(cw - 22, cols >= 5 ? 42 : (cols == 4 ? 46 : 52));
    CGFloat cellH = iconSide + 34;
    CGFloat rowGap = 12;
    NSInteger idx = 0;
    for (JBApp *a in apps) {
        NSInteger col = idx % cols;
        NSInteger row = idx / cols;
        CGRect f = CGRectMake(side + col * (cw + gap), 4 + row * (cellH + rowGap), cw, cellH);
        UIView *cell = [[UIView alloc] initWithFrame:f];
        cell.backgroundColor = [UIColor clearColor];
        [cell addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(rowTapped:)]];
        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(rowLongPressed:)];
        lp.minimumPressDuration = 0.5;
        [cell addGestureRecognizer:lp];
        objc_setAssociatedObject(cell, "bid", a.bundleId, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        CGFloat ix = (cw - iconSide) / 2;
        UIImageView *icon = [[UIImageView alloc] initWithImage:a.icon];
        icon.frame = CGRectMake(ix, 4, iconSide, iconSide);
        CGFloat r = iconSide * 0.225;
        icon.layer.cornerRadius = r;
        icon.layer.cornerCurve = kCACornerCurveContinuous;
        icon.clipsToBounds = YES;
        icon.userInteractionEnabled = NO;
        [cell addSubview:icon];

        // 右上角小星：收藏
        BOOL on = [self.starred containsObject:a.bundleId];
        UIButton *star = [UIButton buttonWithType:UIButtonTypeCustom];
        CGFloat ss = cols >= 5 ? 20 : 24;
        star.frame = CGRectMake(ix + iconSide - ss * 0.75, 4 - ss * 0.15, ss, ss);
        star.backgroundColor = [UIColor colorWithWhite:1 alpha:0.94];
        star.layer.cornerRadius = ss / 2;
        [star setImage:[UIImage systemImageNamed:on ? @"star.fill" : @"star"]
              forState:UIControlStateNormal];
        star.tintColor = on ? JBColorBlue : [UIColor colorWithWhite:0.72 alpha:1];
        star.imageEdgeInsets = UIEdgeInsetsMake(ss * 0.22, ss * 0.22, ss * 0.22, ss * 0.22);
        [star addTarget:self action:@selector(starTapped:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(star, "bid", a.bundleId, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [cell addSubview:star];

        UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(-6, iconSide + 8, cw + 12, cols >= 5 ? 26 : 22)];
        name.text = a.name;
        name.font = [UIFont systemFontOfSize:(cols >= 5 ? 10.5 : (cols == 4 ? 11.5 : 12.5))];
        name.textColor = JBColorText;
        name.textAlignment = NSTextAlignmentCenter;
        name.numberOfLines = cols >= 5 ? 2 : 1;
        name.lineBreakMode = NSLineBreakByTruncatingTail;
        name.userInteractionEnabled = NO;
        [cell addSubview:name];

        [self.list addSubview:cell];
        idx++;
    }
    NSInteger rows = (apps.count + cols - 1) / cols;
    CGFloat total = 4 + rows * (cellH + rowGap) + 8;
    self.list.contentSize = CGSizeMake(w, MAX(total, self.list.bounds.size.height));
}


#pragma mark 交互

- (void)modeTapped:(UITapGestureRecognizer *)g {
    NSString *m = objc_getAssociatedObject(g.view, "mode");
    if (!m.length) return;
    self.mode = m;
    [self refreshModeCards];
}

- (void)refreshModeCards {
    NSArray *modes = @[@"split", @"float", @"full"];
    for (NSInteger i = 0; i < self.modeCards.count; i++) {
        UIView *c = self.modeCards[i];
        BOOL on = [modes[i] isEqualToString:self.mode];
        c.backgroundColor = on ? [UIColor colorWithRed:0.87 green:0.93 blue:1 alpha:1] : JBColorCard;
        c.layer.borderWidth = on ? 2 : 0;
        c.layer.borderColor = JBColorBlue.CGColor;
        UIImageView *iv = [c viewWithTag:401];
        iv.tintColor = on ? JBColorBlue : JBColorText;
    }
    self.hint.text = [self.mode isEqualToString:@"split"] ? @"选两个应用做上下分屏 · 右上角小星收藏"
                    : [self.mode isEqualToString:@"full"] ? @"点应用直接开始 · 以整屏方式打开"
                    : @"点应用直接开始 · 点四周收起";
}

- (void)tabTapped:(UIButton *)b {
    NSString *t = objc_getAssociatedObject(b, "tab");
    if (!t.length) return;
    self.tab = t;
    [self refreshTabs];
    [self buildRows];
}

- (void)refreshTabs {
    NSArray *keys = @[@"star", @"work", @"life", @"all"];
    for (NSInteger i = 0; i < self.tabButtons.count; i++) {
        UIButton *b = self.tabButtons[i];
        BOOL on = [keys[i] isEqualToString:self.tab];
        b.backgroundColor = on ? JBColorBlue : UIColor.clearColor;
        [b setTitleColor:(on ? UIColor.whiteColor : JBColorSub) forState:UIControlStateNormal];
    }
}

static NSString *JBPendingSplit = nil;   // 上下分屏：等着配对的第一个应用
static NSMutableSet *JBOpenSet = nil;    // 我们开过的 App（「结束」要把它们全杀掉）

static void JBRemember(NSString *bid) {
    if (!bid.length) return;
    if (!JBOpenSet) JBOpenSet = [NSMutableSet set];
    [JBOpenSet addObject:bid];
}

static int JBPidForBundle(NSString *bid) {
    int pid = 0;
    @try {
        Class c = NSClassFromString(@"SBApplicationController");
        id ctrl = nil;
        if ([c respondsToSelector:@selector(sharedInstance)])
            ctrl = ((id (*)(id, SEL))objc_msgSend)(c, @selector(sharedInstance));
        NSArray *all = nil;
        if ([ctrl respondsToSelector:@selector(allApplications)])
            all = ((id (*)(id, SEL))objc_msgSend)(ctrl, @selector(allApplications));
        for (id app in all) {
            NSString *b = nil;
            if ([app respondsToSelector:@selector(bundleIdentifier)])
                b = ((id (*)(id, SEL))objc_msgSend)(app, @selector(bundleIdentifier));
            if (![b isEqualToString:bid]) continue;
            id ps = nil;
            if ([app respondsToSelector:@selector(processState)])
                ps = ((id (*)(id, SEL))objc_msgSend)(app, @selector(processState));
            if (ps) pid = ((int (*)(id, SEL))objc_msgSend)(ps, @selector(pid));
            break;
        }
    } @catch (NSException *e) {
        JBLog(@"取 pid 异常：%@", e.reason);
    }
    if (pid <= 0) pid = gsTouchPidForBundle(bid);
    return pid;
}

- (void)openFloatOrReuse:(NSString *)bid done:(void (^)(void))done {
    if (gsItemsByBundle[bid] != nil) {
        JBLog(@"%@ 已经是浮窗，直接用", bid);
        JBRemember(bid);
        if (done) done();
        return;
    }
    CGPoint spot = CGPointMake(self.bounds.size.width * 0.45, self.bounds.size.height * 0.35);
    gsOpenFloatWindow(spot, bid, ^(NSString *error) {
        if (error.length) {
            JBLog(@"浮窗失败：%@ %@", bid, error);
            gsShowToast(error, 0, 2);
            return;
        }
        JBLog(@"浮窗成功：%@", bid);
        JBRemember(bid);
        if (done) done();
    });
}

- (void)startSplitWith:(NSString *)bid {
    NSString *pending = JBPendingSplit;
    BOOL hasFirst = pending.length && ![pending isEqualToString:bid] && gsItemsByBundle[pending] != nil;
    [self dismiss];
    if (hasFirst) {
        [self openFloatOrReuse:bid done:^{
            NSString *err = gsStartSplit(pending, bid);
            if (err.length) {
                JBLog(@"上下分屏失败：%@", err);
                gsShowToast(err, 0, 2);
            } else {
                JBPendingSplit = nil;
                JBLog(@"上下分屏：%@ 上 / %@ 下", pending, bid);
                gsShowToast(@"上下分屏已开", 0, 2);
            }
        }];
        return;
    }
    [self openFloatOrReuse:bid done:^{
        JBPendingSplit = bid;
        gsShowToast(@"先放上半屏，再选一个应用放下半屏", 0, 2);
    }];
}

- (void)rowTapped:(UITapGestureRecognizer *)g {
    NSString *bid = objc_getAssociatedObject(g.view, "bid");
    if (!bid.length) return;
    JBLog(@"开始 %@ 模式=%@", bid, self.mode);
    if ([self.mode isEqualToString:@"split"]) {
        [self startSplitWith:bid];
        return;
    }
    [self dismiss];
    if ([self.mode isEqualToString:@"float"]) {
        [self openFloatOrReuse:bid done:nil];
    } else {
        JBRemember(bid);
        gsOpenApplication(bid);
    }
}

- (void)rowLongPressed:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSString *bid = objc_getAssociatedObject(g.view, "bid");
    if (!bid.length) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:nil message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak JBPanel *weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"设为工作" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        weakSelf.categories[bid] = @"work";
        [weakSelf saveCategories];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"设为生活" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        weakSelf.categories[bid] = @"life";
        [weakSelf saveCategories];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"清除分类" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        [weakSelf.categories removeObjectForKey:bid];
        [weakSelf saveCategories];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController *vc = [self topViewController];
    if (vc) [vc presentViewController:sheet animated:YES completion:nil];
}

- (void)saveCategories {
    JBSetObject(@"Categories", self.categories);
    [self buildRows];
}

- (void)starTapped:(UIButton *)b {
    NSString *bid = objc_getAssociatedObject(b, "bid");
    if (!bid.length) return;
    if ([self.starred containsObject:bid]) [self.starred removeObject:bid];
    else [self.starred addObject:bid];
    JBSetObject(@"Starred", [[self.starred allObjects] componentsJoinedByString:@","]);
    [self buildRows];
}

- (void)layoutForSearch {
    BOOL s = self.searchShown;
    CGFloat w = self.card.bounds.size.width;
    CGFloat h = self.card.bounds.size.height;
    self.search.hidden = !s;
    self.subLabel.hidden = s;
    for (UIView *c in self.modeCards) c.hidden = s;
    self.tabBg.hidden = s;
    CGFloat listY = s ? 104 : (self.tabBg.frame.origin.y + 42 + 10);
    self.list.frame = CGRectMake(0, listY, w, h - listY - 40);
    self.hint.hidden = s;
    [self buildRows];
}

- (void)toggleSearch {
    self.searchShown = !self.searchShown;
    if (self.searchShown) {
        [self layoutForSearch];
        [self.search becomeFirstResponder];
    } else {
        self.filter = nil;
        self.search.text = @"";
        [self.search resignFirstResponder];
        [self layoutForSearch];
    }
}

- (void)searchChanged:(UITextField *)tf {
    self.filter = tf.text;
    [self buildRows];
}

- (BOOL)textFieldShouldReturn:(UITextField *)tf {
    [tf resignFirstResponder];
    return YES;
}

- (void)endAll {
    NSMutableSet *all = [NSMutableSet setWithArray:[gsItemsByBundle allKeys]];
    if (JBOpenSet.count) [all addObjectsFromArray:[JBOpenSet allObjects]];
    JBLog(@"结束全部：%lu 个 App", (unsigned long)all.count);
    for (NSString *bid in all) {
        int pid = JBPidForBundle(bid);
        gsCloseBundle(bid);
        if (pid > 0) {
            kill(pid, SIGKILL);
            JBLog(@"结束：%@ pid=%d", bid, pid);
        }
    }
    [JBOpenSet removeAllObjects];
    [self dismiss];
}

- (void)dismiss {
    [self.search resignFirstResponder];
    if (self.keyRestore && !self.keyRestore.hidden) [self.keyRestore makeKeyWindow];
    [UIView animateWithDuration:0.18 animations:^{
        self.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

- (UIViewController *)topViewController {
    UIWindow *key = nil;
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow *w in ((UIWindowScene *)s).windows) {
            if (w.isKeyWindow && !w.hidden) key = w;
        }
    }
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

@end

#pragma mark - 常驻层

static UIColor *JBColorFromHex(NSString *hex, CGFloat alpha) {
    if (!hex.length) return [UIColor colorWithWhite:0.07 alpha:alpha];
    NSString *h = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (h.length == 3) {
        h = [NSString stringWithFormat:@"%c%c%c%c%c%c",
             [h characterAtIndex:0], [h characterAtIndex:0],
             [h characterAtIndex:1], [h characterAtIndex:1],
             [h characterAtIndex:2], [h characterAtIndex:2]];
    }
    unsigned int v = 0;
    if (![[NSScanner scannerWithString:h] scanHexInt:&v] || h.length < 6)
        return [UIColor colorWithWhite:0.07 alpha:alpha];
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                           green:((v >> 8) & 0xFF) / 255.0
                            blue:(v & 0xFF) / 255.0
                           alpha:alpha];
}

@interface JBHandleView : UIView
@property (nonatomic, strong) UIColor *barColor;
@property (nonatomic) BOOL sideRight;
@property (nonatomic) CGFloat barW;
@property (nonatomic) CGFloat barH;
@end

@implementation JBHandleView

// 热区 28×96（整块可拖可点），可见胶囊 7×48 画在最靠边那一侧
- (void)drawRect:(CGRect)rect {
    [super drawRect:rect];
    UIColor *base = self.barColor ?: [UIColor colorWithWhite:0.07 alpha:0.6];
    CGFloat bw = self.barW > 1 ? self.barW : 7.0;
    CGFloat bh = MIN(self.barH > 1 ? self.barH : 48.0, CGRectGetHeight(self.bounds) - 4.0);
    CGFloat bx = self.sideRight ? (CGRectGetWidth(self.bounds) - bw - 1.5) : 1.5;
    CGRect bar = CGRectMake(bx, (CGRectGetHeight(self.bounds) - bh) / 2.0, bw, bh);
    UIBezierPath *capsule = [UIBezierPath bezierPathWithRoundedRect:bar cornerRadius:bw / 2.0];
    [base setFill];
    [capsule fill];
    // 内侧浅色细线，深浅壁纸都能认出来
    CGRect in = CGRectInset(bar, 2.0, 8.0);
    if (in.size.width > 0.5 && in.size.height > 3) {
        UIBezierPath *line = [UIBezierPath bezierPathWithRoundedRect:in cornerRadius:in.size.width / 2.0];
        [[UIColor colorWithWhite:1.0 alpha:0.66] setFill];
        [line fill];
    }
}

- (void)setBarColor:(UIColor *)c {
    _barColor = c;
    [self setNeedsDisplay];
}

- (void)setSideRight:(BOOL)r {
    _sideRight = r;
    [self setNeedsDisplay];
}
@end

// 透明触摸窗口：默认整窗透传，只有短柄热区（以及展开后的面板/环形菜单）接触摸，
// 不挡键盘、按钮和滚动。
@interface JBWindow : UIWindow
@property (nonatomic, weak) UIView *passthroughExcept;
@property (nonatomic) BOOL modalOpen;
@end

@implementation JBWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.modalOpen) return [super hitTest:point withEvent:event];
    UIView *h = self.passthroughExcept;
    if (h && !h.hidden && h.superview) {
        CGPoint p = [h convertPoint:point fromView:self];
        if (CGRectContainsPoint(h.bounds, p)) return [super hitTest:point withEvent:event];
    }
    return nil;                      // 其它地方一律透传
}

@end

// 短柄专用热区窗口：窗口本身就是热区，自带 scene；窗口内除热区外的区域一律穿透回桌面，
// 否则拖动时扩成整条边缘会吞掉桌面滚动和系统边缘手势。
@interface JBHotWindow : UIWindow
@property (nonatomic, weak) UIView *hot;
@end

@implementation JBHotWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *v = [super hitTest:point withEvent:event];
    if (!v) return nil;
    if (v == self || v == self.rootViewController.view) return nil;   // 背景穿透
    if (self.hot && ([v isDescendantOfView:self.hot] || v == self.hot)) return v;
    return nil;
}

@end

@interface JBSplitUI : NSObject
@property (nonatomic) BOOL booted;
@property (nonatomic) BOOL engineLoaded;
@property (nonatomic) NSInteger bootTries;
@property (nonatomic, strong) UIWindow *window;
@property (nonatomic, strong) JBHandleView *handle;
@property (nonatomic, strong) UIScreenEdgePanGestureRecognizer *edgeGesture;
@property (nonatomic, strong) JBPanel *panel;
@property (nonatomic, strong) UIWindow *handleWindow;   // 短柄专用窄窗口（0.3.0 就是用独立窗口才显示出来）
@property (nonatomic) BOOL handleDragging;                  // 拖动时窗口扩成整条边缘，手指滑出去也不丢触摸
@property (nonatomic) BOOL sweepOpened;                     // 一次手势只允许触发一次内扫
@property (nonatomic) BOOL handlePositioned;                 // 用户是否真的拖过位置（决定用存下的比例还是中线）
@property (nonatomic, strong) UIView *quick;      // 环形快捷菜单
@property (nonatomic) CGFloat dragStartMidY;
@property (nonatomic) CGFloat dragInward;
@property (nonatomic, weak) UIWindow *prevKeyWindow;
@property (nonatomic, copy) NSString *side;
@property (nonatomic) CGFloat handleRatio;   // 0..1 屏幕高度比例
@property (nonatomic) CGFloat handleLength;  // 长边像素
@property (nonatomic, copy) NSString *handleHex;
@property (nonatomic) CGFloat handleAlpha;
@end

@interface JBQuickController : UIView
@property (nonatomic, copy) void (^onPick)(JBApp *app);
@property (nonatomic, strong) NSArray *apps;
@property (nonatomic) CGPoint anchor;
+ (instancetype)presentIn:(UIView *)host anchor:(CGPoint)anchor apps:(NSArray *)apps
                   onPick:(void (^)(JBApp *))pick;
- (void)dismissQuick;
- (void)buildRing;
@end

@interface JBSplitUI (QuickRing)
- (void)jbShowQuickRingAt:(CGPoint)p;
- (void)jbOpenBundle:(NSString *)bid;
@end

@implementation JBSplitUI

+ (instancetype)shared {
    static JBSplitUI *s;
    if (!s) s = [JBSplitUI new];
    return s;
}

- (UIWindowScene *)scene {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]] && s.activationState == UISceneActivationStateForegroundActive)
            return (UIWindowScene *)s;
    }
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if ([s isKindOfClass:[UIWindowScene class]]) return (UIWindowScene *)s;
    }
    return nil;
}

- (void)loadHandlePrefs {
    self.side = JBBool(@"HandleRight", YES) ? @"right" : @"left";
    // 只有用户真的拖过、落了 HandleYSet，才用存下来的比例；否则落安全区中线
    self.handlePositioned = JBBool(@"HandleYSet", NO);
    self.handleRatio = clampd(self.handlePositioned ? (CGFloat)JBStringFloat(@"HandleY") : 0.5, 0.02, 0.98);
    self.handleHex = JBString(@"HandleColor", @"111111");
    CGFloat a = JBStringFloat(@"HandleAlpha");
    self.handleAlpha = clampd(a > 0.0 ? a : 0.9, 0.15, 1.0);   // 设置里的透明度直接生效
}

- (void)boot {
    if (self.window) return;                     // 已经建好，不用再管
    self.bootTries += 1;
    if (!self.engineLoaded) {
        self.engineLoaded = YES;
        @try {
            gsLoadPreferences();   // 引擎靠它读自己的缩放等偏好，构造器停用后由我们主动调一次
        } @catch (NSException *e) {
            JBLog(@"引擎初始化异常：%@", e);
        }
    }
    UIWindowScene *ws = [self scene];
    if (!ws && self.bootTries >= 12) {
        JBLog(@"启动：12 次仍无 windowScene，改用旧式 UIWindow 兜底");
    } else if (!ws) {
        JBLog(@"启动：第 %ld 次没拿到 windowScene，1 秒后再试", (long)self.bootTries);
        if (self.bootTries < 90) {
            [self performSelector:@selector(boot) withObject:nil afterDelay:1.0];
        }
        return;
    }
    @try {
    CGSize scr = [UIScreen mainScreen].bounds.size;

    JBWindow *win = ws ? [[JBWindow alloc] initWithWindowScene:ws]
                       : [[JBWindow alloc] initWithFrame:CGRectMake(0, 0, scr.width, scr.height)];
    win.frame = CGRectMake(0, 0, scr.width, scr.height);
    win.windowLevel = UIWindowLevelStatusBar + 3;
    win.backgroundColor = UIColor.clearColor;
    UIViewController *vc = [UIViewController new];
    UIView *root = [[UIView alloc] initWithFrame:win.bounds];
    root.backgroundColor = UIColor.clearColor;
    root.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    vc.view = root;
    win.rootViewController = vc;
    win.hidden = NO;
    self.window = win;
    win.frame = CGRectMake(0, 0, scr.width, scr.height);   // attach 之后再补一次，防止 bounds 是 0
    self.booted = YES;
    JBSetObject(@"JBWindowOK", @YES);
    JBLog(@"启动：窗口已建好 level=%.0f 第%ld次", (double)win.windowLevel, (long)self.bootTries);

    [self loadHandlePrefs];
    [self ensureHandle];

    [self applyHandle];

    [self healHandleIfNeeded];
    [self normalizeModes];
    for (NSInteger i = 1; i <= 5; i++) {
        [self performSelector:@selector(recheckHandle) withObject:nil afterDelay:(double)i];
    }

    // 边缘向内轻扫呼出（单独 try，别把后面的注册带崩）
    @try {
        UIScreenEdgePanGestureRecognizer *edge =
            [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:self action:@selector(edgeSwiped:)];
        edge.edges = UIRectEdgeLeft | UIRectEdgeRight;
        edge.cancelsTouchesInView = NO;
        [root addGestureRecognizer:edge];
        self.edgeGesture = edge;
        [self applySweep];
    } @catch (NSException *e) {
        JBLog(@"边缘轻扫手势没加上：%@", e.reason);
    }

    JBLog(@"启动：短柄 %@ 比例%.2f 位置已存=%@ 显示开关=%@",
          self.side, self.handleRatio, self.handlePositioned ? @"是" : @"否",
          JBBool(@"ShowHandle", YES) ? @"开" : @"关");
    JBLog(@"启动：短柄 frame=%@ 颜色=%@ alpha=%.2f Enabled=%@",
          NSStringFromCGRect(self.handle.frame), self.handleHex, (double)self.handleAlpha,
          JBBool(@"Enabled", YES) ? @"开" : @"关");

    // 一眼确认注入成功
    UILabel *toast = [[UILabel alloc] initWithFrame:CGRectMake(16, scr.height * 0.40, scr.width - 32, 64)];
    BOOL vis = (self.handleWindow && !self.handleWindow.hidden && self.handle && !self.handle.hidden);
    toast.text = [NSString stringWithFormat:@"季伯分屏 0.6.6 已加载\n短柄%@ %@",
                  vis ? @"已显示" : @"未显示",
                  self.handleWindow ? NSStringFromCGRect(self.handleWindow.frame) : @"无窗口"];
    toast.numberOfLines = 3;
toast.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    toast.textAlignment = NSTextAlignmentCenter;
    toast.textColor = UIColor.whiteColor;
    toast.backgroundColor = [UIColor colorWithWhite:0 alpha:0.88];
    toast.layer.cornerRadius = 14;
    toast.layer.borderWidth = 1.5;
    toast.layer.borderColor = JBColorBlue.CGColor;
    toast.clipsToBounds = YES;
    [root addSubview:toast];
    [toast performSelector:@selector(removeFromSuperview) withObject:nil afterDelay:4.0];

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self,
                                    JBHandlePrefsChanged, CFSTR("com.jiboteng.split/changed"),
                                    NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

    [NSTimer scheduledTimerWithTimeInterval:4.0 target:self selector:@selector(jbWatchdog)
                                   userInfo:nil repeats:YES];

    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(jbRelayout)
                                                 name:UIDeviceOrientationDidChangeNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(jbRelayout)
                                                 name:UIApplicationDidChangeStatusBarFrameNotification object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(jbRelayout)
                                                 name:UIApplicationDidBecomeActiveNotification object:nil];
    } @catch (NSException *e) {
        JBLog(@"启动异常：%@ %@", e.name, e.reason);
    }
}

static void JBHandlePrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                 const void *object, CFDictionaryRef userInfo) {
    JBSplitUI *ui = (__bridge JBSplitUI *)observer;
    [ui normalizeModes];
    [ui loadHandlePrefs];
    [ui applyHandle];
    [ui applySweep];
}

- (void)applySweep {
    // 全屏边缘手势会和系统手势抢触摸，这里恒关；「向内滑」统一从短柄热区识别
    if (!self.edgeGesture) return;
    self.edgeGesture.enabled = NO;
}

- (void)edgeSwiped:(UIScreenEdgePanGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateEnded) return;
    // 环形菜单已下线：这里不再呼出任何东西，只留日志
    CGPoint p = [g locationInView:self.window];
    JBLog(@"边缘轻扫已被忽略 (%.0f,%.0f)", p.x, p.y);
}

- (void)normalizeModes {
    BOOL sp = JBBool(@"ModeSplit", NO);
    BOOL fl = JBBool(@"ModeFloat", YES);
    BOOL fu = JBBool(@"ModeFull", NO);
    NSString *cur = JBString(@"DefaultMode", @"float");
    NSString *pick = nil;
    if (sp && ![cur isEqualToString:@"split"]) pick = @"split";
    else if (fl && ![cur isEqualToString:@"float"]) pick = @"float";
    else if (fu && ![cur isEqualToString:@"full"]) pick = @"full";
    if (!pick.length) return;
    JBSetObject(@"DefaultMode", pick);
    JBSetObject(@"ModeSplit", @([pick isEqualToString:@"split"]));
    JBSetObject(@"ModeFloat", @([pick isEqualToString:@"float"]));
    JBSetObject(@"ModeFull", @([pick isEqualToString:@"full"]));
    JBLog(@"默认模式改成 %@", pick);
}

- (void)recheckHandle {
    if (!self.window) {
        JBLog(@"复查：窗口不在了");
        JBSetObject(@"JBHandleShown", @NO);
        return;
    }
    if (!self.handle || !self.handleWindow) {
        JBLog(@"复查：短柄视图或窄窗口丢了，重建");
        [self ensureHandle];
    }
    if (self.handleWindow.hidden && !self.panel.superview) {
        JBLog(@"复查：短柄窗口被系统藏起来了，重新显示");
        self.handleWindow.hidden = NO;
    }
    BOOL enabled = JBBool(@"Enabled", YES);
    BOOL want = JBBool(@"ShowHandle", YES);
    BOOL show = enabled && want;
    if (!enabled) JBLog(@"复查：启用开关是关的（Enabled=0），短柄按设置不显示");
    else if (!want) JBLog(@"复查：显示边缘短柄开关是关的（ShowHandle=0）");
    if (show && self.handle.hidden) {
        JBLog(@"复查：短柄被藏起来了，重新加回去");
        UIView *host = self.handleWindow.rootViewController.view;
        [host addSubview:self.handle];
        self.handle.hidden = NO;
        [self applyHandle];
    }
    CGRect sb = [self jbScreenBounds];
    CGRect hwf = self.handleWindow.frame;
    BOOL onScreen = CGRectIntersectsRect(hwf, sb) && CGRectGetWidth(hwf) > 1 && CGRectGetHeight(hwf) > 10;
    BOOL visible = show && !self.handle.hidden && onScreen && !self.handleWindow.hidden;
    JBLog(@"复查：窗口=%@ 层=%.0f hidden=%@ 短柄hidden=%@ 可见=%@",
          NSStringFromCGRect(hwf), (double)self.handleWindow.windowLevel,
          self.handleWindow.hidden ? @"是" : @"否", self.handle.hidden ? @"是" : @"否",
          visible ? @"是" : @"否");
    JBSetObject(@"JBHandleShown", @(visible));
}

- (void)healHandleIfNeeded {
    NSString *ver = JBString(@"JBHealVer", @"");
    if ([ver isEqualToString:@"0.6.6"]) return;
    BOOL enabled = JBBool(@"Enabled", YES);
    BOOL show = JBBool(@"ShowHandle", YES);
    JBLog(@"自检：Enabled=%@ ShowHandle=%@", enabled ? @"开" : @"关", show ? @"开" : @"关");
    if (!enabled) {
        JBLog(@"自愈：启用开关是关的（这会让短柄完全不出），强制打开");
        JBSetObject(@"Enabled", @YES);
        enabled = YES;
    }
    if (!show) {
        JBLog(@"自愈：显示短柄被写成关，强制打开");
        JBSetObject(@"ShowHandle", @YES);
    }
    JBSetObject(@"JBHealVer", @"0.6.6");
    [self applyHandle];
}

- (void)ensureHandle {
    if (!self.handleWindow) {
        UIWindowScene *ws = self.window.windowScene ?: [self scene];
        JBHotWindow *hw = ws ? [[JBHotWindow alloc] initWithWindowScene:ws]
                             : [[JBHotWindow alloc] initWithFrame:CGRectMake(0, 0, 28, 96)];
        hw.windowLevel = UIWindowLevelStatusBar + 6;    // 必须比主窗口(状态栏+3)高，否则一开浮窗就被盖住
        hw.backgroundColor = UIColor.clearColor;
        hw.hidden = NO;
        UIViewController *vc = [UIViewController new];
        vc.view.backgroundColor = UIColor.clearColor;
        hw.rootViewController = vc;
        self.handleWindow = hw;
        JBLog(@"短柄：专用窗口已建 level=%.0f scene=%@", (double)hw.windowLevel, ws ? @"有" : @"无");
    }
    UIView *host = self.handleWindow.rootViewController.view;
    if (self.handle && self.handle.superview == host) return;
    JBHandleView *h = [[JBHandleView alloc] initWithFrame:host.bounds];
    h.opaque = NO;
    h.backgroundColor = UIColor.clearColor;
    h.userInteractionEnabled = YES;
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTapped:)];
    tap.cancelsTouchesInView = NO;
    [h addGestureRecognizer:tap];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePanned:)];
    pan.maximumNumberOfTouches = 1;
    pan.cancelsTouchesInView = NO;
    [h addGestureRecognizer:pan];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPressed:)];
    lp.minimumPressDuration = 0.65;   // 长按才换边，轻点不被抢
    [h addGestureRecognizer:lp];
    [host addSubview:h];
    if ([self.handleWindow isKindOfClass:JBHotWindow.class]) ((JBHotWindow *)self.handleWindow).hot = h;
    self.handle = h;
    JBLog(@"短柄：热区视图已建");
}

- (CGRect)jbScreenBounds {
    UIWindowScene *ws = self.window.windowScene ?: [self scene];
    if (ws) return ws.coordinateSpace.bounds;
    return [UIScreen mainScreen].bounds;
}

- (UIEdgeInsets)jbSafeInsets {
    UIEdgeInsets i = self.window.safeAreaInsets;
    if (i.top < 20) i.top = 59;
    if (i.bottom < 10) i.bottom = 34;
    return i;
}

- (void)applyHandle {
    if (!self.window) return;
    [self ensureHandle];
    if (!self.handle || !self.handleWindow) return;
    BOOL show = JBBool(@"Enabled", YES) && JBBool(@"ShowHandle", YES);

    CGRect sb = [self jbScreenBounds];
    CGFloat W = CGRectGetWidth(sb), H = CGRectGetHeight(sb);
    if (W < 100 || H < 100) { CGSize s = [UIScreen mainScreen].bounds.size; W = s.width; H = s.height; }
    if (W < 100 || H < 100) { W = 430; H = 932; }
    UIEdgeInsets si = [self jbSafeInsets];

    CGFloat barW = clampd(JBStringFloat(@"HandleBarW") > 0.5 ? JBStringFloat(@"HandleBarW") : 7.0, 6.0, 8.0);
    CGFloat barH = clampd(JBStringFloat(@"HandleBarH") > 0.5 ? JBStringFloat(@"HandleBarH") : 48.0, 44.0, 52.0);
    CGFloat touchW = MAX(44.0, barW + 32.0);        // 热区比可见胶囊宽不少，贴边一按就中
    CGFloat touchH = MAX(104.0, barH + 52.0);

    CGFloat topY = si.top + 8.0;
    CGFloat botY = H - si.bottom - 8.0;
    if (botY - topY < touchH) botY = topY + touchH;
    CGFloat cy = self.handlePositioned ? (topY + self.handleRatio * (botY - topY))
                                       : (topY + botY) / 2.0;   // 没拖过就落安全区中线
    cy = MIN(MAX(cy, topY + touchH / 2.0), botY - touchH / 2.0);

    BOOL right = [self.side isEqualToString:@"right"];
    CGFloat x = right ? (W - touchW) : 0.0;

    if (self.handleDragging) {
        // 拖动中把窗口拉成整条边缘：手指纵向滑出热区也还在窗口里，不会半路丢触摸
        self.handleWindow.frame = CGRectMake(x, 0, touchW, H);
        self.handle.frame = CGRectMake(0, cy - touchH / 2.0, touchW, touchH);
    } else {
        self.handleWindow.frame = CGRectMake(x, cy - touchH / 2.0, touchW, touchH);
        self.handle.frame = CGRectMake(0, 0, touchW, touchH);
    }
    self.handleWindow.hidden = !show;
    self.handleWindow.alpha = 1.0;
    self.handleWindow.windowLevel = UIWindowLevelStatusBar + 6;
    self.handle.hidden = !show;
    self.handle.sideRight = right;
    self.handle.barW = barW;
    self.handle.barH = barH;
    self.handle.barColor = JBColorFromHex(self.handleHex, self.handleAlpha);
    [self.handle setNeedsDisplay];
    JBSetObject(@"JBHandleShown", @(show));
    NSString *info = [NSString stringWithFormat:@"窗口=%@ frame=%@ 短柄=%@ level=%.0f 屏幕=%.0fx%.0f 安全区=%.0f/%.0f",
                      self.handleWindow.hidden ? @"藏" : @"显", NSStringFromCGRect(self.handleWindow.frame),
                      self.handle.hidden ? @"藏" : @"显",
                      (double)self.handleWindow.windowLevel, (double)W, (double)H,
                      (double)si.top, (double)si.bottom];
    JBSetObject(@"JBHandleInfo", info);
}

- (void)jbWatchdog {
    if (!self.window) {
        [self boot];
        return;
    }
    if (!self.handle || !self.handleWindow) {
        [self ensureHandle];
        [self applyHandle];
        JBLog(@"看门狗：短柄丢了，已重建");
        return;
    }
    if (self.handleWindow.hidden && JBBool(@"ShowHandle", YES) && !self.panel.superview) {
        self.handleWindow.hidden = NO;
        [self applyHandle];
        JBLog(@"看门狗：短柄窗口被藏，已放出来");
        return;
    }
    BOOL show = JBBool(@"Enabled", YES) && JBBool(@"ShowHandle", YES);
    UIView *host = self.handleWindow.rootViewController.view;
    if (show && (self.handle.hidden || self.handle.superview != host)) {
        [host addSubview:self.handle];
        if ([self.handleWindow isKindOfClass:JBHotWindow.class]) ((JBHotWindow *)self.handleWindow).hot = self.handle;
        [self applyHandle];
        JBLog(@"看门狗：短柄不在窗口上，已挂回去");
        return;
    }
    // 场景变了（旧窗口的 windowScene 是粘住的）：拆掉重建
    UIWindowScene *ws = [self scene];
    if (ws && self.handleWindow.windowScene != ws) {
        self.handleWindow = nil;
        self.handle = nil;
        [self applyHandle];
        JBLog(@"看门狗：场景变了，短柄窗口已重建");
        return;
    }
    CGRect sb = [self jbScreenBounds];
    if (!CGRectIntersectsRect(self.handleWindow.frame, sb) && show) {
        [self applyHandle];
        JBLog(@"看门狗：短柄跑到屏幕外，已重新贴边");
    }
}

- (void)jbSyncModal {
    if ([self.window isKindOfClass:[JBWindow class]])
        ((JBWindow *)self.window).modalOpen = (self.panel.superview != nil) || (self.quick != nil);
}

- (void)jbRelayout {
    // 转屏或状态栏高度变了：等布局稳定再重新贴边
    [self performSelector:@selector(applyHandle) withObject:nil afterDelay:0.35];
}

- (void)handleTapped:(UITapGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateEnded) return;
    [self togglePanel];
}

- (void)handlePanned:(UIPanGestureRecognizer *)g {
    CGRect sb = [self jbScreenBounds];
    CGFloat H = CGRectGetHeight(sb), W = CGRectGetWidth(sb);
    if (H < 100) { CGSize s = [UIScreen mainScreen].bounds.size; W = s.width; H = s.height; }
    if (H < 100) { H = 932; W = 430; }
    UIEdgeInsets si = [self jbSafeInsets];
    CGFloat touchH = MAX(96.0, CGRectGetHeight(self.handle.bounds));
    CGFloat topY = si.top + 8.0;
    CGFloat botY = H - si.bottom - 8.0;

    CGPoint t = [g translationInView:self.handleWindow];
    BOOL isLeft = [self.side isEqualToString:@"left"];
    BOOL inwardDir = isLeft ? (t.x > 0) : (t.x < 0);          // 朝屏幕内侧
    CGFloat inward = isLeft ? t.x : -t.x;                      // 内侧为正的位移量
    BOOL mostlyHorizontal = fabs(t.x) > fabs(t.y) * 1.20;

    if (g.state == UIGestureRecognizerStateBegan) {
        self.dragStartMidY = CGRectGetMidY(self.handleWindow.frame);
        self.dragInward = 0;
        self.sweepOpened = NO;
        // 窗口扩成整条边缘，手指纵向滑出去也不会丢触摸
        self.handleDragging = YES;
        [self applyHandle];
        return;
    }

    if (g.state == UIGestureRecognizerStateChanged) {
        // 向内侧滑够 48pt 直接呼出面板（和轻点同一个页面，不是环形菜单）
        if (inwardDir && mostlyHorizontal && inward >= 48.0) {
            if (!self.sweepOpened && JBBool(@"SweepEdge", YES) && !self.panel.superview) {
                self.sweepOpened = YES;
                self.handleDragging = NO;
                [self applyHandle];
                [self togglePanel];
                JBLog(@"短柄：内滑 %.0fpt → 面板", inward);
            }
            return;
        }
        if (inwardDir && mostlyHorizontal) return;      // 横向但不够 48pt，什么都不做
        // 主要纵向 → 上下挪短柄（2pt 起就动，跟手）
        if (fabs(t.y) > fabs(t.x)) {
            CGFloat midY = MIN(MAX(self.dragStartMidY + t.y, topY + touchH / 2.0), botY - touchH / 2.0);
            self.handleRatio = clampd((midY - topY) / MAX(botY - topY, 1.0), 0.0, 1.0);
            self.handlePositioned = YES;
            [self applyHandle];
        }
        return;
    }

    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled ||
        g.state == UIGestureRecognizerStateFailed) {
        self.handleDragging = NO;
        self.dragInward = 0;
        BOOL swept = self.sweepOpened;
        self.sweepOpened = NO;
        // 手指基本没动（<8pt）就当成轻点：比纯 tap 手势宽容，呼出更灵
        BOOL tapped = (fabs(t.x) < 8.0 && fabs(t.y) < 8.0);
        if (self.handlePositioned) {
            JBSetObject(@"HandleY", @(self.handleRatio));
            JBSetObject(@"HandleYSet", @YES);
        }
        [UIView animateWithDuration:0.22 animations:^{ [self applyHandle]; }];
        if (tapped && !swept) [self togglePanel];
    }
}

- (void)handleLongPressed:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    BOOL wasRight = [self.side isEqualToString:@"right"];
    self.side = wasRight ? @"left" : @"right";
    JBSetObject(@"HandleSide", self.side);
    JBSetObject(@"HandleRight", @(!wasRight));
    self.handleDragging = NO;
    [UIView animateWithDuration:0.22 animations:^{
        [self applyHandle];
    }];
    UIImpactFeedbackGenerator *fb = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [fb impactOccurred];
    gsShowToast(wasRight ? @"短柄已移到左侧" : @"短柄已移到右侧", 0, 2);
    JBLog(@"短柄：长按换到 %@", self.side);
}

- (void)togglePanel {
    if (self.panel.superview) {
        [self.panel dismiss];
        self.panel = nil;
        [self jbSyncModal];
        [self applyHandle];                         // 收起后把短柄放回来
        JBLog(@"面板：收起");
        return;
    }
    CGRect b = self.window.bounds;
    // 让面板能吃键盘：先把当前 key 窗口记下来，收起时还回去
    UIWindow *prev = nil;
    for (UIWindow *w in self.window.windowScene.windows) {
        if (w != self.window && w.isKeyWindow) prev = w;
    }
    self.prevKeyWindow = prev;
    if (!self.window.isKeyWindow) [self.window makeKeyWindow];

    JBPanel *p = [[JBPanel alloc] initWithFrame:CGRectMake(0, 0, b.size.width, b.size.height)];
    p.keyRestore = prev;
    p.alpha = 0;
    [p build];
    [self.window.rootViewController.view addSubview:p];
    self.panel = p;
    self.handleWindow.hidden = YES;                 // 面板开着时把短柄让开，别压在卡片边上
    CGRect finalCard = p.card.frame;
    p.card.frame = CGRectOffset(finalCard, 0, 48);
    [UIView animateWithDuration:0.26 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        p.alpha = 1;
        p.card.frame = finalCard;
    } completion:nil];
    [self jbSyncModal];
    JBLog(@"面板：打开");
}

@end

#pragma mark - 环形快捷菜单

@implementation JBQuickController {
    CGPoint _center;
    CGFloat _radius;
}

+ (instancetype)presentIn:(UIView *)host anchor:(CGPoint)anchor apps:(NSArray *)apps
                   onPick:(void (^)(JBApp *))pick {
    JBQuickController *q = [[JBQuickController alloc] initWithFrame:host.bounds];
    q.backgroundColor = UIColor.clearColor;
    q.apps = apps;
    q.anchor = anchor;
    q.onPick = pick;
    [host addSubview:q];
    [q buildRing];
    return q;
}

- (void)buildRing {
    CGSize s = self.bounds.size;
    if (s.width < 100) s = CGSizeMake(430, 932);
    BOOL rightSide = self.anchor.x > s.width / 2.0;
    _radius = MIN(MAX(MIN(s.width, s.height) * 0.23, 90.0), 134.0);
    _center = CGPointMake(rightSide ? self.anchor.x - _radius - 44 : self.anchor.x + _radius + 44,
                          self.anchor.y);
    _center.x = MIN(MAX(_center.x, _radius + 44), s.width - _radius - 44);
    _center.y = MIN(MAX(_center.y, _radius + 76), s.height - _radius - 70);

    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                        action:@selector(bgTapped:)];
    [self addGestureRecognizer:tap];

    NSInteger n = self.apps.count;
    for (NSInteger i = 0; i < n; i++) {
        JBApp *a = self.apps[i];
        CGFloat ang = -M_PI_2 + (2.0 * M_PI / (CGFloat)MAX(n, 1)) * (CGFloat)i;
        CGPoint c = CGPointMake(_center.x + _radius * cos(ang), _center.y + _radius * sin(ang));

        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.frame = CGRectMake(c.x - 27, c.y - 27, 54, 54);
        btn.tag = i;
        btn.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.20];
        btn.layer.cornerRadius = 27;
        btn.layer.cornerCurve = kCACornerCurveContinuous;
        btn.layer.borderWidth = 0.8;
        btn.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
        [btn addTarget:self action:@selector(itemTapped:) forControlEvents:UIControlEventTouchUpInside];

        UIImageView *iv = [[UIImageView alloc] initWithImage:a.icon];
        iv.frame = CGRectMake(8, 8, 38, 38);
        iv.layer.cornerRadius = 10;
        iv.layer.cornerCurve = kCACornerCurveContinuous;
        iv.clipsToBounds = YES;
        iv.userInteractionEnabled = NO;
        [btn addSubview:iv];
        [self addSubview:btn];

        btn.center = _center;
        btn.transform = CGAffineTransformMakeScale(0.3, 0.3);
        btn.alpha = 0;
        [UIView animateWithDuration:0.34 delay:0.012 * i
             usingSpringWithDamping:0.72 initialSpringVelocity:0.6
                            options:UIViewAnimationOptionCurveEaseOut animations:^{
            btn.center = c;
            btn.transform = CGAffineTransformIdentity;
            btn.alpha = 1;
        } completion:nil];
    }

    UIButton *close = [UIButton buttonWithType:UIButtonTypeCustom];
    close.frame = CGRectMake(_center.x - 23, _center.y - 23, 46, 46);
    close.backgroundColor = [UIColor colorWithWhite:0.1 alpha:0.72];
    close.layer.cornerRadius = 23;
    [close setTitle:@"×" forState:UIControlStateNormal];
    [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:24 weight:UIFontWeightMedium];
    [close addTarget:self action:@selector(bgTapped:) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:close];
    close.transform = CGAffineTransformMakeScale(0.4, 0.4);
    close.alpha = 0;
    [UIView animateWithDuration:0.3 animations:^{
        close.transform = CGAffineTransformIdentity;
        close.alpha = 1;
    }];
}

- (void)bgTapped:(id)sender {
    [self dismissQuick];
}

- (void)itemTapped:(UIButton *)btn {
    if (btn.tag < 0 || btn.tag >= (NSInteger)self.apps.count) return;
    JBApp *a = self.apps[btn.tag];
    void (^pick)(JBApp *) = self.onPick;
    [UIView animateWithDuration:0.12 animations:^{
        btn.transform = CGAffineTransformMakeScale(1.18, 1.18);
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self dismissQuick];
        if (pick) pick(a);
    });
}

- (void)dismissQuick {
    for (UIView *v in self.subviews) {
        if (![v isKindOfClass:[UIButton class]]) continue;
        [UIView animateWithDuration:0.16 animations:^{
            v.transform = CGAffineTransformMakeScale(0.4, 0.4);
            v.alpha = 0;
        }];
    }
    [UIView animateWithDuration:0.2 animations:^{ self.alpha = 0; } completion:^(BOOL f) {
        [self removeFromSuperview];
    }];
}

@end

@implementation JBSplitUI (QuickRing)

- (NSArray *)jbQuickApps {
    NSArray *all = JBLoadApps();
    NSMutableArray *out = [NSMutableArray array];
    NSString *star = JBString(@"Starred", nil);
    if (star.length) {
        for (NSString *bid in [star componentsSeparatedByString:@","]) {
            if (!bid.length) continue;
            for (JBApp *a in all) {
                if ([a.bundleId isEqualToString:bid]) { [out addObject:a]; break; }
            }
            if (out.count >= 8) break;
        }
    }
    if (out.count < 8) {
        for (JBApp *a in all) {
            if ([out containsObject:a]) continue;
            [out addObject:a];
            if (out.count >= 8) break;
        }
    }
    return out;
}

- (void)jbShowQuickRingAt:(CGPoint)p {
    if (self.quick) {
        [(JBQuickController *)self.quick dismissQuick];
        self.quick = nil;
        return;
    }
    if (self.panel.superview) {
        [self.panel dismiss];
        self.panel = nil;
    }
    NSArray *apps = [self jbQuickApps];
    if (!apps.count) {
        gsShowToast(@"没读到应用清单", 0, 2);
        return;
    }
    __weak typeof(self) ws = self;
    self.quick = [JBQuickController presentIn:self.window anchor:p apps:apps onPick:^(JBApp *a) {
        ws.quick = nil;
        [ws jbSyncModal];
        [ws jbOpenBundle:a.bundleId];
    }];
}

- (void)jbOpenBundle:(NSString *)bid {
    if (!bid.length) return;
    NSString *mode = JBString(@"DefaultMode", @"float");
    CGSize scr = self.window.bounds.size;
    if (scr.width < 100) scr = CGSizeMake(430, 932);
    CGPoint spot = CGPointMake(scr.width * 0.45, scr.height * 0.35);
    BOOL inFloat = (gsItemsByBundle[bid] != nil);
    JBLog(@"环形菜单：%@ 模式=%@", bid, mode);

    if ([mode isEqualToString:@"full"] && !inFloat) {
        JBRemember(bid);
        gsOpenApplication(bid);
        return;
    }
    if ([mode isEqualToString:@"split"]) {
        NSString *pending = JBPendingSplit;
        BOOL hasFirst = pending.length && ![pending isEqualToString:bid] && gsItemsByBundle[pending] != nil;
        if (inFloat) {
            if (hasFirst) {
                NSString *err = gsStartSplit(pending, bid);
                if (err.length) gsShowToast(err, 0, 2);
                else { JBPendingSplit = nil; gsShowToast(@"上下分屏已开", 0, 2); }
            } else {
                JBPendingSplit = bid;
                gsShowToast(@"先放上半屏，再选一个应用放下半屏", 0, 2);
            }
            return;
        }
        gsOpenFloatWindow(spot, bid, ^(NSString *error) {
            if (error.length) { gsShowToast(error, 0, 2); return; }
            JBRemember(bid);
            if (hasFirst) {
                NSString *err = gsStartSplit(pending, bid);
                if (err.length) gsShowToast(err, 0, 2);
                else { JBPendingSplit = nil; gsShowToast(@"上下分屏已开", 0, 2); }
            } else {
                JBPendingSplit = bid;
                gsShowToast(@"先放上半屏，再选一个应用放下半屏", 0, 2);
            }
        });
        return;
    }

    // 悬浮小窗（默认）
    if (inFloat) { JBRemember(bid); gsShowToast(@"已经是浮窗了", 0, 1); return; }
    gsOpenFloatWindow(spot, bid, ^(NSString *error) {
        if (error.length) { gsShowToast(error, 0, 2); return; }
        JBRemember(bid);
    });
}

@end

__attribute__((constructor)) static void JiboUIInit(void) {
    @autoreleasepool {
        JBLog(@"constructor：季伯分屏 0.6.6 已注入 SpringBoard");
        JBSetObject(@"JBAlive", @YES);          // 设置页「已注入」开关读它
        JBSetObject(@"JBWindowOK", @NO);        // 建窗前先置否
        [[JBSplitUI shared] performSelector:@selector(boot) withObject:nil afterDelay:1.2];
    }
}
