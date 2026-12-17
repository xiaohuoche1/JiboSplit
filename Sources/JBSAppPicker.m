#import "JBSAppPicker.h"
#import <objc/message.h>

/* 应用清单直接从 SpringBoard 的 LSApplicationWorkspace 取，不依赖键盘输入。
 * 图标拿不到时退回首字母色块，保证列表永远可用。 */
static NSArray *JBSInstalledApps(void) {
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
    for (id proxy in all) {
        if (![proxy respondsToSelector:bidSel]) continue;
        NSString *bid=((id(*)(id,SEL))objc_msgSend)(proxy,bidSel);
        NSString *name=[proxy respondsToSelector:nameSel]
            ? ((id(*)(id,SEL))objc_msgSend)(proxy,nameSel) : nil;
        if (![bid isKindOfClass:NSString.class] || !bid.length) continue;
        if (![name isKindOfClass:NSString.class] || !name.length) name=bid;
        if ([bid isEqualToString:@"com.apple.springboard"]) continue;
        [result addObject:[@{@"id":bid,@"name":name,@"proxy":proxy} mutableCopy]];
    }
    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return result;
}
static UIImage *JBSAppIcon(NSDictionary *app) {
    id proxy=app[@"proxy"];
    SEL s=NSSelectorFromString(@"iconDataForVariant:");
    if (proxy && [proxy respondsToSelector:s]) {
        for (int v=2;v>=0;--v) {
            NSData *data=((id(*)(id,SEL,int))objc_msgSend)(proxy,s,v);
            if (![data isKindOfClass:NSData.class] || !data.length) continue;
            UIImage *image=[UIImage imageWithData:data];
            if (image) return image;
        }
    }
    return nil;
}
static UIImage *JBSLetterIcon(NSString *name) {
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

@interface JBSAppPicker () <UITableViewDataSource,UITableViewDelegate> {
    NSArray *_apps;
    NSString *_firstID;
    NSString *_firstName;
}
@property(nonatomic) UITableView *table;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *hintLabel;
@end

@implementation JBSAppPicker
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.backgroundColor=[UIColor colorWithRed:0.12 green:0.12 blue:0.14 alpha:0.88];
        self.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        _apps=JBSInstalledApps();

        CGFloat cardW=MIN(360,frame.size.width-28);
        CGFloat cardH=MIN(560,frame.size.height*0.78);
        UIView *card=[UIView new];
        card.backgroundColor=UIColor.secondarySystemBackgroundColor;
        card.layer.cornerRadius=18;
        card.clipsToBounds=YES;
        card.frame=CGRectMake((frame.size.width-cardW)/2,(frame.size.height-cardH)/2,cardW,cardH);
        card.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin|
                              UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleBottomMargin;
        [self addSubview:card];

        self.titleLabel=[UILabel new];
        self.titleLabel.text=@"选择第一个应用";
        self.titleLabel.font=[UIFont boldSystemFontOfSize:17];
        self.titleLabel.textAlignment=NSTextAlignmentCenter;
        self.titleLabel.frame=CGRectMake(16,14,cardW-32,22);
        [card addSubview:self.titleLabel];

        self.hintLabel=[UILabel new];
        self.hintLabel.text=@"点一个应用，再点第二个；不支持同一应用双开";
        self.hintLabel.font=[UIFont systemFontOfSize:12];
        self.hintLabel.textColor=UIColor.secondaryLabelColor;
        self.hintLabel.textAlignment=NSTextAlignmentCenter;
        self.hintLabel.numberOfLines=0;
        self.hintLabel.frame=CGRectMake(16,38,cardW-32,30);
        [card addSubview:self.hintLabel];

        CGFloat tableY=74, tableH=cardH-tableY-54;
        self.table=[[UITableView alloc] initWithFrame:CGRectMake(0,tableY,cardW,tableH)
                                                style:UITableViewStylePlain];
        self.table.backgroundColor=UIColor.clearColor;
        self.table.dataSource=self;
        self.table.delegate=self;
        self.table.rowHeight=54;
        [card addSubview:self.table];

        UIView *line=[UIView new];
        line.backgroundColor=UIColor.separatorColor;
        line.frame=CGRectMake(0,cardH-54,cardW,0.5);
        [card addSubview:line];

        UIButton *cancel=[UIButton buttonWithType:UIButtonTypeSystem];
        cancel.frame=CGRectMake(0,cardH-54,cardW,54);
        [cancel setTitle:@"取消" forState:UIControlStateNormal];
        cancel.titleLabel.font=[UIFont systemFontOfSize:17];
        [cancel addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];
        [card addSubview:cancel];
    }
    return self;
}
- (void)showIn:(UIView *)host {
    if (!host) return;
    self.frame=host.bounds;
    self.alpha=0;
    [host addSubview:self];
    [UIView animateWithDuration:0.18 animations:^{ self.alpha=1; }];
}
- (void)hide { [self removeFromSuperview]; }
- (void)cancelTapped {
    void (^cancel)(void)=self.onCancel;
    [self hide];
    if (cancel) cancel();
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section { return (NSInteger)_apps.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSString *reuse=@"jbs-app";
    UITableViewCell *cell=[tv dequeueReusableCellWithIdentifier:reuse];
    if (!cell) cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
    NSDictionary *app=_apps[(NSUInteger)ip.row];
    cell.textLabel.text=app[@"name"];
    cell.textLabel.font=[UIFont systemFontOfSize:16];
    cell.detailTextLabel.text=app[@"id"];
    cell.detailTextLabel.font=[UIFont systemFontOfSize:11];
    cell.detailTextLabel.textColor=UIColor.secondaryLabelColor;
    UIImage *icon=app[@"icon"];
    if (![icon isKindOfClass:UIImage.class]) {
        icon=JBSAppIcon(app) ?: JBSLetterIcon(app[@"name"]);
        ((NSMutableDictionary *)app)[@"icon"]=icon;
    }
    cell.imageView.image=icon;
    BOOL chosen=[app[@"id"] isEqualToString:_firstID];
    cell.accessoryType=chosen ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    cell.contentView.alpha=chosen ? 0.45 : 1.0;
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *app=_apps[(NSUInteger)ip.row];
    NSString *bid=app[@"id"];
    if (!_firstID) {
        _firstID=[bid copy];
        _firstName=[app[@"name"] copy];
        self.titleLabel.text=[NSString stringWithFormat:@"再选第二个（已选 %@）",_firstName];
        [tv reloadData];
        return;
    }
    if ([bid isEqualToString:_firstID]) {
        self.hintLabel.text=@"不能用同一个应用，请选另一个";
        self.hintLabel.textColor=UIColor.systemRedColor;
        return;
    }
    void (^pick)(NSString *,NSString *)=self.onPick;
    [self hide];
    if (pick) pick(_firstID,bid);
}
@end
