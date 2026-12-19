#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include "PSListController.h"

// 0.2.0-alpha2: the bundle ships this class as its own executable again.
// The device told us exactly why the binary-free variant failed:
// "未能载入软件包…因为未能找到其可执行文件的位置。" So PreferenceBundle gets a
// real Mach-O named by CFBundleExecutable, signed with ldid + entitlements
// (the pattern 季伯归类's working panel uses). superclass stays undefined here
// and resolves from the system Preferences framework at load time.
// PSRadioGroupSpecifier 在这套 Preferences 里只画出标题、没有选项（实机反馈
// "后面没有选项，不能选择"）。所以自己画一段分段控件：值直接写进插件偏好域，
// 写完再发一次通知，SpringBoard 侧立刻能读到。
@interface PSSpecifier : NSObject
- (id)propertyForKey:(NSString *)key;
@end

@interface PSTableCell : UITableViewCell
@property(nonatomic, retain) id specifier;
- (id)initWithStyle:(UITableViewCellStyle)style
    reuseIdentifier:(NSString *)reuseIdentifier
          specifier:(id)specifier;
- (void)refreshCellContentsWithSpecifier:(id)specifier;
@end

static NSString *JBSSegmentDomain(id specifier) {
    NSString *domain=[specifier propertyForKey:@"defaults"];
    return domain.length ? domain : @"com.jiboteng.split";
}

@interface JBSSegmentCell : PSTableCell
@end

@implementation JBSSegmentCell {
    UISegmentedControl *_seg;
    NSArray<NSNumber *> *_values;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style
              reuseIdentifier:(NSString *)reuseIdentifier
                    specifier:(id)specifier {
    if ((self=[super initWithStyle:style reuseIdentifier:reuseIdentifier specifier:specifier])) {
        self.selectionStyle=UITableViewCellSelectionStyleNone;
        self.textLabel.hidden=YES;
        self.detailTextLabel.hidden=YES;
        _seg=[[UISegmentedControl alloc] initWithItems:@[]];
        _seg.apportionsSegmentWidthsByContent=NO;
        _seg.selectedSegmentIndex=UISegmentedControlNoSegment;
        if (@available(iOS 13.0, *)) {
            _seg.selectedSegmentTintColor=UIColor.systemBlueColor;
        }
        [_seg addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
        [self.contentView addSubview:_seg];
        [self refreshCellContentsWithSpecifier:specifier];
    }
    return self;
}

- (void)refreshCellContentsWithSpecifier:(id)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    NSArray *titles=[specifier propertyForKey:@"segmentTitles"];
    NSArray *values=[specifier propertyForKey:@"segmentValues"];
    _values=nil;
    if ([values isKindOfClass:NSArray.class] && values.count) {
        NSMutableArray<NSNumber *> *nums=[NSMutableArray array];
        for (id v in values) [nums addObject:@([v integerValue])];
        _values=nums;
    }
    if ([titles isKindOfClass:NSArray.class] && titles.count) {
        [_seg removeAllSegments];
        for (NSInteger i=(NSInteger)titles.count-1; i>=0; i--) {
            NSString *t=titles[(NSUInteger)i];
            [_seg insertSegmentWithTitle:([t isKindOfClass:NSString.class] ? t : @"")
                                 atIndex:0 animated:NO];
        }
    }
    NSString *key=[specifier propertyForKey:@"key"];
    NSInteger current=[specifier propertyForKey:@"default"] ? [[specifier propertyForKey:@"default"] integerValue] : 0;
    if (key.length) {
        id saved=(__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                                 (__bridge CFStringRef)JBSSegmentDomain(specifier));
        if (saved) current=[saved integerValue];
    }
    NSInteger idx=_values ? (NSInteger)[_values indexOfObject:@(current)] : current;
    NSInteger segCount=(NSInteger)_seg.numberOfSegments;
    if (idx>=0 && idx<segCount) _seg.selectedSegmentIndex=idx;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w=self.contentView.bounds.size.width, h=self.contentView.bounds.size.height;
    if (w<60 || h<24) return;
    _seg.frame=CGRectMake(16, floor((h-32)/2), w-32, 32);
}

- (void)segmentChanged:(UISegmentedControl *)seg {
    id specifier=self.specifier;
    NSString *key=[specifier propertyForKey:@"key"];
    if (!key.length || !_values) return;
    NSInteger idx=seg.selectedSegmentIndex;
    if (idx<0 || idx>=(NSInteger)_values.count) return;
    NSInteger value=[_values[(NSUInteger)idx] integerValue];
    NSString *domain=JBSSegmentDomain(specifier);
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)@(value),
                             (__bridge CFStringRef)domain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.jiboteng.split/preferences"),NULL,NULL,true);
}

@end

@interface JBSplitPrefsController : PSListController
@end
static NSBundle *panel;
static char sponsorKey;
static NSBundle *panelBundle(void) {
    if (panel && [panel pathForResource:@"Root" ofType:@"plist"]) return panel;
    // <jbroot>/Library/MobileSubstrate/DynamicLibraries/JBSplitPrefs.dylib
    //   → <jbroot>/Library/PreferenceBundles/JBSplitPrefs.bundle
    Dl_info info;
    if (dladdr((void *)&panelBundle,&info) && info.dli_fname) {
        NSString *dylib=[NSString stringWithUTF8String:info.dli_fname];
        NSString *library=[[[dylib stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]
                           stringByDeletingLastPathComponent];
        NSString *path=[library stringByAppendingPathComponent:@"PreferenceBundles/JBSplitPrefs.bundle"];
        NSBundle *found=[NSBundle bundleWithPath:path];
        if (found) panel=found;
    }
    if (!panel) panel=[NSBundle bundleForClass:JBSplitPrefsController.class];
    return panel;
}
static void message(UIViewController *page, NSString *text) {
    if (page.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"季伯分屏" message:text preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [page presentViewController:alert animated:YES completion:nil];
}
static void closeSponsor(id object,SEL cmd) {
    UIViewController *page=(UIViewController *)object;
    UIViewController *sheet=objc_getAssociatedObject(object,&sponsorKey);
    if (!sheet || page.presentedViewController!=sheet) return;
    [sheet dismissViewControllerAnimated:YES completion:^{
        objc_setAssociatedObject(object,&sponsorKey,nil,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }];
}
static void showSponsor(id object,SEL cmd) {
    UIViewController *page=(UIViewController *)object;
    if (page.presentedViewController) return;
    NSBundle *owner=panelBundle();
    UIImage *image=[UIImage imageNamed:@"SponsorQR.png" inBundle:owner compatibleWithTraitCollection:nil];
    if (!image) {
        // Private payment artwork is added locally OUTSIDE the sealed bundle.
        // Derive the Library path from the loaded bundle: works with both schemes.
        NSString *library=[[owner.bundlePath stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
        NSString *path=[library stringByAppendingPathComponent:@"PreferenceLoader/Preferences/JiboSplit/SponsorQR.png"];
        image=[UIImage imageWithContentsOfFile:path];
    }
    if (!image) { message(page,@"此包未附带收款码图片；请使用包含 SponsorQR.png 的本地完整包。"); return; }
    UIViewController *vc=[UIViewController new];
    vc.modalPresentationStyle=UIModalPresentationOverFullScreen;
    vc.view.backgroundColor=[UIColor colorWithWhite:0 alpha:0.55];
    UIControl *backdrop=[UIControl new];
    backdrop.translatesAutoresizingMaskIntoConstraints=NO;
    [backdrop addTarget:object action:NSSelectorFromString(@"closeSponsorPanel") forControlEvents:UIControlEventTouchUpInside];
    [vc.view addSubview:backdrop];
    UIScrollView *card=[UIScrollView new];
    card.backgroundColor=UIColor.secondarySystemBackgroundColor;
    card.layer.cornerRadius=16; card.clipsToBounds=YES;
    card.alwaysBounceVertical=NO; card.translatesAutoresizingMaskIntoConstraints=NO;
    [vc.view addSubview:card];
    UILabel *title=[UILabel new]; title.text=@"赞助一下（喝杯饮料）";
    title.font=[UIFont boldSystemFontOfSize:17]; title.textAlignment=NSTextAlignmentCenter; title.numberOfLines=0;
    UIImageView *qr=[[UIImageView alloc] initWithImage:image];
    qr.contentMode=UIViewContentModeScaleAspectFit;
    qr.layer.cornerRadius=8; qr.clipsToBounds=YES;
    UIView *qrContainer=[UIView new]; qr.translatesAutoresizingMaskIntoConstraints=NO; [qrContainer addSubview:qr];
    UILabel *hint=[UILabel new];
    hint.text=@"微信扫一扫上面的二维码即可赞助，也可以截图后从相册选图付款";
    hint.font=[UIFont systemFontOfSize:13]; hint.textColor=UIColor.secondaryLabelColor;
    hint.textAlignment=NSTextAlignmentCenter; hint.numberOfLines=0;
    UIButton *close=[UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"关闭" forState:UIControlStateNormal]; close.titleLabel.font=[UIFont systemFontOfSize:15];
    [close addTarget:object action:NSSelectorFromString(@"closeSponsorPanel") forControlEvents:UIControlEventTouchUpInside];
    UIStackView *content=[[UIStackView alloc] initWithArrangedSubviews:@[title,qrContainer,hint,close]];
    content.axis=UILayoutConstraintAxisVertical; content.spacing=12; content.translatesAutoresizingMaskIntoConstraints=NO;
    [card addSubview:content];
    NSLayoutConstraint *width=[card.widthAnchor constraintEqualToConstant:300]; width.priority=999;
    NSLayoutConstraint *height=[card.heightAnchor constraintEqualToAnchor:content.heightAnchor constant:32]; height.priority=750;
    UILayoutGuide *safe=vc.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [backdrop.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
        [backdrop.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
        [backdrop.topAnchor constraintEqualToAnchor:vc.view.topAnchor],
        [backdrop.bottomAnchor constraintEqualToAnchor:vc.view.bottomAnchor],
        [card.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor],
        [card.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],width,height,
        [card.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16],
        [card.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16],
        [card.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor constant:12],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor constant:-12],
        [content.leadingAnchor constraintEqualToAnchor:card.contentLayoutGuide.leadingAnchor constant:16],
        [content.trailingAnchor constraintEqualToAnchor:card.contentLayoutGuide.trailingAnchor constant:-16],
        [content.topAnchor constraintEqualToAnchor:card.contentLayoutGuide.topAnchor constant:16],
        [content.bottomAnchor constraintEqualToAnchor:card.contentLayoutGuide.bottomAnchor constant:-16],
        [content.widthAnchor constraintEqualToAnchor:card.frameLayoutGuide.widthAnchor constant:-32],
        [qr.centerXAnchor constraintEqualToAnchor:qrContainer.centerXAnchor],
        [qr.topAnchor constraintEqualToAnchor:qrContainer.topAnchor],
        [qr.bottomAnchor constraintEqualToAnchor:qrContainer.bottomAnchor],
        [qr.widthAnchor constraintEqualToConstant:200],
        [qr.heightAnchor constraintEqualToConstant:272],
        [close.heightAnchor constraintGreaterThanOrEqualToConstant:40]
    ]];
    objc_setAssociatedObject(object,&sponsorKey,vc,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [page presentViewController:vc animated:YES completion:nil];
}
// ---- 运行状态：读 SpringBoard 侧回写到 com.jiboteng.split/LastStatus 的文本 ----
static NSString *currentStatus(void) {
    CFPropertyListRef v=CFPreferencesCopyAppValue((__bridge CFStringRef)@"LastStatus",
                                                  (__bridge CFStringRef)@"com.jiboteng.split");
    NSString *text=nil;
    if (v) {
        if (CFGetTypeID(v)==CFStringGetTypeID()) text=[(__bridge NSString *)v copy];
        CFRelease(v);
    }
    return text;
}
static void joinQQ(id object,SEL cmd) {
    NSURL *qq=[NSURL URLWithString:@"mqqapi://card/show_pslcard?src_type=internal&version=1&uin=934601686&card_type=group&source=qrcode"];
    [[UIApplication sharedApplication] openURL:qq options:@{} completionHandler:^(BOOL ok) {
        if (!ok) {
            NSURL *web=[NSURL URLWithString:@"https://qun.qq.com/"];
            [[UIApplication sharedApplication] openURL:web options:@{} completionHandler:nil];
        }
    }];
}
@implementation JBSplitPrefsController
- (NSBundle *)bundle { return panelBundle(); }
- (NSArray *)specifiers {
    // Read through the superclass getter so setSpecifiers: and reloads stay in
    // sync; this class never writes the private _specifiers ivar itself.
    NSArray *existing=[super specifiers];
    if ([existing isKindOfClass:[NSArray class]] && existing.count) return existing;
    NSArray *loaded=[(PSListController *)self loadSpecifiersFromPlistName:@"Root" target:self];
    if (loaded.count) {
        [self setSpecifiers:loaded];
        return loaded;
    }
    return existing;
}
// 这套 Preferences 连自定义 cell 类都不解析（实机只剩一行空白），所以单选改用
// 多行 PSSwitchCell：每行带一个 segmentValue，读写都拦下来映射到同一个 key。
- (NSInteger)segmentValueOf:(id)specifier {
    id sv=[specifier propertyForKey:@"segmentValue"];
    if (![sv respondsToSelector:@selector(integerValue)]) return NSIntegerMin;
    return [sv integerValue];
}

- (NSString *)domainOf:(id)specifier {
    NSString *domain=[specifier propertyForKey:@"defaults"];
    return domain.length ? domain : @"com.jiboteng.split";
}

- (id)readPreferenceValue:(id)specifier {
    NSInteger seg=[self segmentValueOf:specifier];
    if (seg==NSIntegerMin) return [super readPreferenceValue:specifier];
    NSString *key=[specifier propertyForKey:@"key"];
    NSInteger current=seg;
    id def=[specifier propertyForKey:@"default"];
    if ([def respondsToSelector:@selector(integerValue)]) current=[def integerValue];
    if (key.length) {
        id saved=(__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                                 (__bridge CFStringRef)[self domainOf:specifier]);
        if (saved) current=[saved integerValue];
    }
    return @(current==seg);
}

- (void)setPreferenceValue:(id)value specifier:(id)specifier {
    NSInteger seg=[self segmentValueOf:specifier];
    if (seg==NSIntegerMin) { [super setPreferenceValue:value specifier:specifier]; return; }
    if (![value boolValue]) {
        // 单选里"关掉当前项"没有意义，拨回去。
        [self reloadSpecifier:specifier];
        return;
    }
    NSString *key=[specifier propertyForKey:@"key"];
    if (!key.length) return;
    NSString *domain=[self domainOf:specifier];
    CFPreferencesSetAppValue((__bridge CFStringRef)key, (__bridge CFPropertyListRef)@(seg),
                             (__bridge CFStringRef)domain);
    CFPreferencesAppSynchronize((__bridge CFStringRef)domain);
    [self reloadSpecifiers];   // 同组其余几行跟着改
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("com.jiboteng.split/preferences"),NULL,NULL,true);
}

- (void)applyStatus {
    id group=[self specifierForID:@"statusGroup"];
    if (!group) return;
    NSString *text=currentStatus();
    // 完全没有回写 = SpringBoard 侧从未跑到 reloadPreferences，最常见原因是装完没注销。
    if (!text.length) text=@"尚无回写：SpringBoard 侧还没加载本插件，或两项开关未开启。装完 deb 后必须注销一次桌面（respring），再回这里点“刷新状态”。";
    [group setProperty:text forKey:@"footerText"];
    [self reloadSpecifier:group];
}
- (void)refreshStatus {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         (__bridge CFStringRef)@"com.jiboteng.split/preferences",NULL,NULL,true);
    [self applyStatus];
    __weak typeof(self) weak=self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,(int64_t)(1.2*NSEC_PER_SEC)),dispatch_get_main_queue(),^{
        [weak applyStatus];
    });
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"季伯分屏";
    [self installHeaderCard];
}

// 设置页顶部一张卡片：图标 + 名字 + 一句话 + 版本，替代原来光秃秃的列表头。
- (UITableView *)settingsTable {
    id table=nil;
    @try { table=[self valueForKey:@"table"]; } @catch (id ignored) {}
    if ([table isKindOfClass:UITableView.class]) return table;
    if ([self.view isKindOfClass:UITableView.class]) return (UITableView *)self.view;
    for (UIView *v in self.view.subviews)
        if ([v isKindOfClass:UITableView.class]) return (UITableView *)v;
    return nil;
}

- (void)installHeaderCard {
    UITableView *table=[self settingsTable];
    if (!table) return;
    CGFloat width = UIScreen.mainScreen.bounds.size.width;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 118)];

    UIView *card = [[UIView alloc] initWithFrame:CGRectMake(16, 8, width - 32, 102)];
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 16;
    card.layer.cornerCurve = kCACornerCurveContinuous;
    [header addSubview:card];

    UIImage *icon = [UIImage imageNamed:@"JBSplitIcon-v4" inBundle:[self bundle]
                     compatibleWithTraitCollection:nil];
    if (icon) {
        UIImageView *view = [[UIImageView alloc] initWithImage:icon];
        view.frame = CGRectMake(16, 23, 56, 56);
        view.layer.cornerRadius = 13;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        view.clipsToBounds = YES;
        [card addSubview:view];
    }

    CGFloat pillW = 72;
    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(88, 20, width - 32 - 104 - pillW, 26)];
    name.text = @"季伯分屏";
    name.font = [UIFont systemFontOfSize:19 weight:UIFontWeightBold];
    [card addSubview:name];

    UILabel *tagline = [[UILabel alloc] initWithFrame:CGRectMake(88, 47, width - 32 - 104, 18)];
    tagline.text = @"上下分屏 · 悬浮小窗 · 原生窗格";
    tagline.font = [UIFont systemFontOfSize:12.5];
    tagline.textColor = UIColor.secondaryLabelColor;
    [card addSubview:tagline];

    NSDictionary *info = [[self bundle] infoDictionary];
    NSString *version = info[@"CFBundleShortVersionString"] ?: @"";
    NSString *build = info[@"CFBundleVersion"] ?: @"";
    // 右上角状态胶囊：一眼看出插件有没有被 SpringBoard 加载。
    BOOL enabled = NO;
    id enValue = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("Enabled"),
                                                                 CFSTR("com.jiboteng.split"));
    if (enValue) enabled = [enValue boolValue];
    UIView *pill = [[UIView alloc] initWithFrame:CGRectMake(CGRectGetMaxX(card.bounds) - 16 - pillW, 22, pillW, 24)];
    pill.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    pill.backgroundColor = enabled
        ? [UIColor colorWithRed:0.16 green:0.68 blue:0.32 alpha:0.15]
        : [UIColor colorWithWhite:0.5 alpha:0.12];
    pill.layer.cornerRadius = 12;
    [card addSubview:pill];
    UIView *dot = [[UIView alloc] initWithFrame:CGRectMake(10, 9, 6, 6)];
    dot.backgroundColor = enabled ? [UIColor colorWithRed:0.16 green:0.68 blue:0.32 alpha:1]
                                  : [UIColor colorWithWhite:0.55 alpha:1];
    dot.layer.cornerRadius = 3;
    [pill addSubview:dot];
    UILabel *pillText = [[UILabel alloc] initWithFrame:CGRectMake(21, 0, pillW - 24, 24)];
    pillText.text = enabled ? @"已启用" : @"未开启";
    pillText.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
    pillText.textColor = enabled ? [UIColor colorWithRed:0.10 green:0.55 blue:0.26 alpha:1]
                                 : UIColor.secondaryLabelColor;
    [pill addSubview:pillText];

    UILabel *ver = [[UILabel alloc] initWithFrame:CGRectMake(88, 68, width - 32 - 104, 16)];
    ver.text = build.length ? [NSString stringWithFormat:@"版本 %@ (%@)", version, build]
                            : [NSString stringWithFormat:@"版本 %@", version];
    ver.font = [UIFont systemFontOfSize:11];
    ver.textColor = UIColor.tertiaryLabelColor;
    [card addSubview:ver];

    table.tableHeaderView = header;

    UILabel *footer = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, width, 46)];
    footer.text = @"季伯分屏 · 由 季伯腾 制作";
    footer.textAlignment = NSTextAlignmentCenter;
    footer.font = [UIFont systemFontOfSize:11.5];
    footer.textColor = UIColor.tertiaryLabelColor;
    table.tableFooterView = footer;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self applyStatus];
    [self maybeShowGuideOnce];
}

/* 说明窗口：设置里点开随时能看，首次进设置页会自动弹一次「使用说明」。 */
static NSString *const kGuideShownKey=@"GuideShownV3";
- (void)showGuideText:(NSString *)text {
    if (self.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"使用说明"
                                                                 message:text
                                                          preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"我明白了" style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *a) {
        [alert dismissViewControllerAnimated:YES completion:nil];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)showGuide {
    [self showGuideText:@"1. 呼出：屏幕边缘那条细短柄往屏幕里轻扫或轻点，弹出选应用面板；长按短柄可左右换边、可继续上次分屏，上下拖可调高度。\n\n2. 三种模式（面板顶部三张卡）：\n上下分屏 —— 依次点两个应用，上下各占一半；\n悬浮小窗 —— 点一个应用，以小窗浮在桌面上；\n全屏打开 —— 点一个应用，跳过窗口直接整屏拉起。\n\n3. 分屏操作：按住中间药丸拖动调比例，双击回对半，拖到最上或最下退出那一侧。顶栏五颗：交换 / 悬浮 / 全屏 / 结束 / 关闭。\n\n4. 小窗操作：按住顶部横幅拖动，右下角小三角缩放；贴边会收成半隐藏的方块按钮，点一下还原。横幅四颗：搜索 / 全屏 / 结束 / 关闭。\n\n5. 关闭与结束：「关闭」只收窗口，应用继续在后台跑；红色「结束」才会把插件拉起的应用进程一次收掉。\n\n6. 收藏分类：面板下方是 常用 / 工作 / 生活 / 全部 四页。点应用右侧 ★ 收藏，默认进「常用」；长按 ★ 可以换到工作或生活。\n\n7. 搜索：点「搜索」展开搜索条，支持中文名、全拼、拼音首字母；再点「收起」回到列表。\n\n8. 强校验的应用会先尝试放进窗口，接不上画面时弹一次询问，选「改用原生窗格」后由系统正规启动再缩进窗口。设置里「清空兼容性记录」可以重置这些判断。\n\n9. 横屏自动切成左右分屏；键盘弹出时分屏整块上收、小窗上移。\n\n10. 圆角半径、短柄长度、分隔条抓手都能在设置里调；出问题进「查看运行日志」。"];
}
- (void)maybeShowGuideOnce {
    id shown=(__bridge_transfer id)CFPreferencesCopyAppValue((__bridge CFStringRef)kGuideShownKey,
                                                             CFSTR("com.jiboteng.split"));
    if (shown && [shown boolValue]) return;
    CFPreferencesSetAppValue((__bridge CFStringRef)kGuideShownKey, (__bridge CFPropertyListRef)@YES,
                             CFSTR("com.jiboteng.split"));
    CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
    [self showGuide];
}
// 直接把 trace.log 最后 200 行摊在这里，省得再去开 Filza。
- (void)showLog {
    if (self.presentedViewController) return;
    NSString *path=@"/var/mobile/Library/JiboSplit/trace.log";
    NSString *text=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text.length) text=@"还没有日志。分屏用一次之后这里就会有记录。";
    NSArray<NSString *> *lines=[text componentsSeparatedByString:@"\n"];
    if (lines.count>200) lines=[lines subarrayWithRange:NSMakeRange(lines.count-200,200)];
    NSString *shown=[lines componentsJoinedByString:@"\n"];
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"运行日志"
                                                                 message:nil
                                                          preferredStyle:UIAlertControllerStyleAlert];
    UITextView *tv=[[UITextView alloc] initWithFrame:CGRectMake(0,0,268,300)];
    tv.text=shown;
    tv.editable=NO;
    tv.font=[UIFont monospacedSystemFontOfSize:9.5 weight:UIFontWeightRegular];
    tv.backgroundColor=UIColor.clearColor;
    [alert setValue:tv forKey:@"accessoryView"];
    [alert addAction:[UIAlertAction actionWithTitle:@"复制" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a){
        UIPasteboard.generalPasteboard.string=shown;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}
// 「清空兼容性记录」：把 NativeOnlyApps / RiskyApps 全部清掉，
// 让之前被判定为"接不上画面"的应用重新有机会放进窗口。
- (void)clearCompat {
    if (self.presentedViewController) return;
    UIAlertController *alert=[UIAlertController alertControllerWithTitle:@"清空兼容性记录"
                                                                 message:@"被标记过的应用会重新尝试放进窗口；如果它确实接不上，下次仍然会再问一次。"
                                                          preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a){
        CFPreferencesSetAppValue((__bridge CFStringRef)@"NativeOnlyApps", (__bridge CFPropertyListRef)@[],
                                 CFSTR("com.jiboteng.split"));
        CFPreferencesSetAppValue((__bridge CFStringRef)@"RiskyApps", (__bridge CFPropertyListRef)@[],
                                 CFSTR("com.jiboteng.split"));
        CFPreferencesAppSynchronize(CFSTR("com.jiboteng.split"));
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             (__bridge CFStringRef)@"com.jiboteng.split/preferences",NULL,NULL,true);
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
- (void)showSponsor { showSponsor(self,_cmd); }
- (void)closeSponsorPanel { closeSponsor(self,_cmd); }
- (void)joinQQGroup { joinQQ(self,_cmd); }
@end
