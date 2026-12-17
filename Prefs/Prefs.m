#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "PSListController.h"

// A real class in __objc_classlist lets NSBundle and Preferences discover the
// page through NSPrincipalClass and detail. No one-shot constructor registration.
@interface JBSplitPrefsController : PSListController
@end
static NSBundle *panel;
static char specKey, sponsorKey;
static NSBundle *panelBundle(void) {
    if (!panel) panel=[NSBundle bundleForClass:JBSplitPrefsController.class];
    return panel;
}
static id bundle(id self,SEL cmd) { return panelBundle(); }
static id specifiers(id self,SEL cmd) {
    // PSListController itself reads/resets _specifiers during reload and writes.
    // Sharing that cache avoids a stale independent associated-only array.
    Ivar cache=class_getInstanceVariable(PSListController.class,"_specifiers");
    id rows=cache ? object_getIvar(self,cache) : objc_getAssociatedObject(self,&specKey);
    if (!rows) {
        rows=[(PSListController *)self loadSpecifiersFromPlistName:@"Root" target:self];
        if (rows) {
            if (cache) object_setIvarWithStrongDefault(self,cache,rows);
            else objc_setAssociatedObject(self,&specKey,rows,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    return rows;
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
    // The static page class belongs to this bundle; initialize on first use.
    panel=panelBundle();
    UIImage *image=[UIImage imageNamed:@"SponsorQR.png" inBundle:panel compatibleWithTraitCollection:nil];
    if (!image) {
        // Private payment artwork is added locally OUTSIDE the sealed bundle.
        // Derive the Library path from the loaded bundle: works with both schemes.
        NSString *library=[[panel.bundlePath stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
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
- (NSBundle *)bundle { return bundle(self,_cmd); }
- (NSArray *)specifiers { return specifiers(self,_cmd); }
- (void)showSponsor { showSponsor(self,_cmd); }
- (void)closeSponsorPanel { closeSponsor(self,_cmd); }
- (void)joinQQGroup { joinQQ(self,_cmd); }
@end
