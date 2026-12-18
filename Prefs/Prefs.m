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

    UILabel *name = [[UILabel alloc] initWithFrame:CGRectMake(88, 20, width - 32 - 104, 26)];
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
    UILabel *ver = [[UILabel alloc] initWithFrame:CGRectMake(88, 68, width - 32 - 104, 16)];
    ver.text = build.length ? [NSString stringWithFormat:@"版本 %@ (%@)", version, build]
                            : [NSString stringWithFormat:@"版本 %@", version];
    ver.font = [UIFont systemFontOfSize:11];
    ver.textColor = UIColor.tertiaryLabelColor;
    [card addSubview:ver];

    table.tableHeaderView = header;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self applyStatus];
}
- (void)showSponsor { showSponsor(self,_cmd); }
- (void)closeSponsorPanel { closeSponsor(self,_cmd); }
- (void)joinQQGroup { joinQQ(self,_cmd); }
@end
