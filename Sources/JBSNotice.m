#import "JBSNotice.h"

/* SpringBoard 里的 modal 会抢 key window，撤销时容易把桌面一起带崩（实测点“取消”
 * 直接注销）。所以这里全部改成普通子视图：进窗口 addSubview、退出 removeFromSuperview，
 * 不碰 key window、不碰 presentedViewController、不需要键盘。 */
@implementation JBSNotice

+ (void)showIn:(UIView *)host title:(NSString *)title message:(NSString *)message
       actions:(NSArray<NSDictionary *> *)actions {
    if (!host) return;
    JBSNotice *notice=[[JBSNotice alloc] initWithFrame:host.bounds];
    notice.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
    notice.backgroundColor=[UIColor colorWithWhite:0 alpha:0.55];
    [host addSubview:notice];

    CGFloat cardW=MIN(320,host.bounds.size.width-32);
    CGFloat pad=16;
    UIFont *titleFont=[UIFont boldSystemFontOfSize:17];
    UIFont *msgFont=[UIFont systemFontOfSize:13];
    CGFloat innerW=cardW-pad*2;

    UILabel *titleLabel=[UILabel new];
    titleLabel.font=titleFont;
    titleLabel.textAlignment=NSTextAlignmentCenter;
    titleLabel.numberOfLines=0;
    titleLabel.text=title;

    CGFloat titleH=0;
    if (title.length) {
        titleH=ceil([title boundingRectWithSize:CGSizeMake(innerW,CGFLOAT_MAX)
                                        options:NSStringDrawingUsesLineFragmentOrigin
                                     attributes:@{NSFontAttributeName:titleFont}
                                        context:nil].size.height);
    }
    CGFloat msgH=0;
    if (message.length) {
        msgH=ceil([message boundingRectWithSize:CGSizeMake(innerW,CGFLOAT_MAX)
                                        options:NSStringDrawingUsesLineFragmentOrigin
                                     attributes:@{NSFontAttributeName:msgFont}
                                        context:nil].size.height);
    }
    CGFloat rowH=48;
    CGFloat buttonsH=actions.count*rowH;
    CGFloat cardH=pad+titleH+(titleH&&msgH?8:0)+msgH+(buttonsH?pad*0.9:0)+buttonsH+pad*0.4;

    UIView *card=[[UIView alloc] initWithFrame:CGRectMake((host.bounds.size.width-cardW)/2,
                                                          (host.bounds.size.height-cardH)/2,
                                                          cardW,cardH)];
    card.backgroundColor=UIColor.secondarySystemBackgroundColor;
    card.layer.cornerRadius=18;
    card.clipsToBounds=YES;
    card.autoresizingMask=UIViewAutoresizingFlexibleLeftMargin|UIViewAutoresizingFlexibleRightMargin|
                          UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleBottomMargin;
    [notice addSubview:card];

    CGFloat y=pad;
    if (title.length) { titleLabel.frame=CGRectMake(pad,y,innerW,titleH); [card addSubview:titleLabel]; y+=titleH; }
    if (message.length) {
        UILabel *msg=[UILabel new];
        msg.font=msgFont;
        msg.textColor=UIColor.secondaryLabelColor;
        msg.textAlignment=NSTextAlignmentCenter;
        msg.numberOfLines=0;
        msg.text=message;
        msg.frame=CGRectMake(pad,y+(title.length?8:0),innerW,msgH);
        [card addSubview:msg];
        y+=msgH+(title.length?8:0);
    }
    if (buttonsH) {
        y+=pad*0.9;
        for (NSDictionary *action in actions) {
            UIView *line=[UIView new];
            line.backgroundColor=UIColor.separatorColor;
            line.frame=CGRectMake(0,y,cardW,0.5);
            [card addSubview:line];
            UIButton *button=[UIButton buttonWithType:UIButtonTypeSystem];
            button.frame=CGRectMake(0,y,cardW,rowH);
            NSString *label=action[@"title"];
            [button setTitle:label forState:UIControlStateNormal];
            BOOL destructive=[action[@"destructive"] boolValue];
            BOOL cancel=[action[@"cancel"] boolValue];
            [button setTitleColor:destructive?UIColor.systemRedColor:
                                    (cancel?UIColor.secondaryLabelColor:UIColor.systemBlueColor)
                       forState:UIControlStateNormal];
            button.titleLabel.font=[UIFont systemFontOfSize:17];
            objc_setAssociatedObject(button,JBSNoticeHandlerKey,action,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [button addTarget:notice action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
            [card addSubview:button];
            y+=rowH;
        }
    }
    notice.alpha=0;
    [UIView animateWithDuration:0.18 animations:^{ notice.alpha=1; }];
}
- (void)buttonTapped:(UIButton *)button {
    NSDictionary *action=objc_getAssociatedObject(button,JBSNoticeHandlerKey);
    [self removeFromSuperview];
    JBSAction handler=action[@"handler"];
    if (handler) handler();
}
@end
