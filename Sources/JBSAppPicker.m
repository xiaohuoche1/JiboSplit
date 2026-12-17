#import "JBSAppPicker.h"
#import "JBSFavorites.h"
#import <objc/message.h>
#import <CoreFoundation/CoreFoundation.h>
#import <objc/runtime.h>

static char JBSStarBundleKey;
static NSString *JBSPinyinInitials(NSString *name);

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
        [result addObject:[@{@"id":bid,@"name":name,@"proxy":proxy,
                            @"initials":JBSPinyinInitials(name)} mutableCopy]];
    }
    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a,NSDictionary *b){
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return result;
}
/* 真图标：优先 SpringBoard 自己的图标绘制（UIColor/主题都一致），
 * 再退到 LSApplicationProxy 的图标数据，最后从 App 包里直接读 PNG。
 * 顺手把 40x40 的显示尺寸作为第二返回值，避免 cell 里再缩放。 */
/* SpringBoard 里键盘焦点不可靠（alert 里的文本框点不出键盘），所以不做输入框搜索，
 * 改成系统原生的字母索引条：按应用名转拉丁首字母分组，右侧 A–Z 一点直达。 */
static NSString *JBSSectionKey(NSString *name) {
    if (!name.length) return @"#";
    NSMutableString *latin=[name mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)latin,NULL,kCFStringTransformToLatin,false);
    CFStringTransform((__bridge CFMutableStringRef)latin,NULL,kCFStringTransformStripCombiningMarks,false);
    unichar c=[latin length] ? [latin characterAtIndex:0] : '#';
    if ((c>='a'&&c<='z')||(c>='A'&&c<='Z'))
        return [[NSString stringWithCharacters:&c length:1] uppercaseString];
    return @"#";
}
static NSString *JBSPinyinInitials(NSString *name) {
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
static NSArray *JBSSectionsFromApps(NSArray *apps) {
    NSMutableDictionary *map=[NSMutableDictionary dictionary];
    for (NSDictionary *app in apps) {
        NSString *key=JBSSectionKey(app[@"name"]);
        NSMutableArray *list=map[key];
        if (!list) { list=[NSMutableArray array]; map[key]=list; }
        [list addObject:app];
    }
    NSMutableArray *sections=[NSMutableArray array];
    NSArray *keys=[map.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a,NSString *b){
        if ([a isEqualToString:@"#"]) return NSOrderedDescending;
        if ([b isEqualToString:@"#"]) return NSOrderedAscending;
        return [a compare:b];
    }];
    for (NSString *key in keys) [sections addObject:@{@"title":key,@"apps":map[key]}];
    return sections;
}

static UIImage *JBSSystemIconImage(NSString *bundleID) {
    if (!bundleID.length) return nil;
    Class imageClass=[UIImage class];
    SEL sel=NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if (![imageClass respondsToSelector:sel]) return nil;
    for (int format=2;format>=0;--format) {
        UIImage *image=((id(*)(id,SEL,id,int,double))objc_msgSend)(imageClass,sel,bundleID,format,3.0);
        if ([image isKindOfClass:UIImage.class]) return image;
    }
    return nil;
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
static UIImage *JBSAppIcon(NSDictionary *app) {
    UIImage *system=JBSSystemIconImage(app[@"id"]);
    if (system) return system;
    UIImage *packed=JBSBundleIconImage(app);
    if (packed) return packed;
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

@interface JBSAppPicker () <UITableViewDataSource,UITableViewDelegate,UITextFieldDelegate> {
    NSArray *_apps;
    NSArray *_sections;
    NSArray *_starred;
    NSString *_firstID;
    NSString *_firstName;
}
@property(nonatomic) UITableView *table;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *hintLabel;
@property(nonatomic) UITextField *searchField;
@property(nonatomic) BOOL systemKeyboard;
@property(nonatomic) UIView *keypad;
@property(nonatomic) UIView *card;
@property(nonatomic) CGFloat cardH;
@end

@implementation JBSAppPicker
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self=[super initWithFrame:frame])) {
        self.backgroundColor=[UIColor colorWithRed:0.12 green:0.12 blue:0.14 alpha:0.88];
        self.autoresizingMask=UIViewAutoresizingFlexibleWidth|UIViewAutoresizingFlexibleHeight;
        _apps=JBSInstalledApps();
        _sections=JBSSectionsFromApps(_apps);
        [self rebuildStarred];

        CGFloat cardW=MIN(360,frame.size.width-28);
        CGFloat cardH=MIN(560,frame.size.height*0.78);
        UIView *card=[UIView new];
        card.backgroundColor=UIColor.secondarySystemBackgroundColor;
        card.layer.cornerRadius=18;
        card.clipsToBounds=YES;
        card.frame=CGRectMake((frame.size.width-cardW)/2,(frame.size.height-cardH)/2,cardW,cardH);
        self.card=card;
        self.cardH=cardH;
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
        self.hintLabel.text=@"点应用两次；点右侧星标可收藏，收藏会置顶";
        self.hintLabel.font=[UIFont systemFontOfSize:12];
        self.hintLabel.textColor=UIColor.secondaryLabelColor;
        self.hintLabel.textAlignment=NSTextAlignmentCenter;
        self.hintLabel.numberOfLines=0;
        self.hintLabel.frame=CGRectMake(16,38,cardW-32,26);
        [card addSubview:self.hintLabel];

        // 搜索：SpringBoard 里键盘能不能弹取决于系统，所以除了输入框还留了右侧 A–Z 索引，
        // 键盘不弹也能跳着找。
        self.searchField=[[UITextField alloc] initWithFrame:CGRectMake(16,68,cardW-32,36)];
        self.searchField.backgroundColor=UIColor.tertiarySystemBackgroundColor;
        self.searchField.layer.cornerRadius=10;
        self.searchField.font=[UIFont systemFontOfSize:14];
        self.searchField.placeholder=@"搜应用名 / 拼音首字母，如 dy 找抖音";
        self.searchField.clearButtonMode=UITextFieldViewModeWhileEditing;
        self.searchField.returnKeyType=UIReturnKeyDone;
        self.searchField.leftView=[[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"magnifyingglass"]];
        self.searchField.leftViewMode=UITextFieldViewModeAlways;
        self.searchField.leftView.frame=CGRectMake(0,0,28,20);
        self.searchField.leftView.contentMode=UIViewContentModeCenter;
        [self.searchField addTarget:self action:@selector(searchChanged:) forControlEvents:UIControlEventEditingChanged];
        // 默认用自建小键盘（系统键盘在 SpringBoard 里不一定能弹）；
        // 设置页打开“使用系统输入法”后，点输入框就直接进系统键盘。
        self.systemKeyboard=CFPreferencesGetAppBooleanValue(CFSTR("UseSystemKeyboard"),
                                                           CFSTR("com.jiboteng.split"),NULL);
        self.searchField.delegate=self;
        [card addSubview:self.searchField];

        CGFloat tableY=112, tableH=cardH-tableY-54;
        self.table=[[UITableView alloc] initWithFrame:CGRectMake(0,tableY,cardW,tableH)
                                                style:UITableViewStylePlain];
        self.table.backgroundColor=UIColor.clearColor;
        self.table.dataSource=self;
        self.table.delegate=self;
        self.table.rowHeight=54;
        self.table.keyboardDismissMode=UIScrollViewKeyboardDismissModeOnDrag;
        self.table.sectionIndexBackgroundColor=UIColor.clearColor;
        self.table.sectionIndexColor=UIColor.systemIndigoColor;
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
- (void)setSinglePick:(BOOL)singlePick {
    _singlePick=singlePick;
    if (singlePick) {
        self.titleLabel.text=@"选择悬浮小窗的应用";
        self.hintLabel.text=@"选一个应用，它会以小窗浮在桌面上；点右侧星标可收藏";
    }
}
- (void)buildKeypad {
    if (self.keypad) return;
    CGFloat keypadH=200;
    UIView *pad=[[UIView alloc] initWithFrame:CGRectMake(0,self.cardH-54-keypadH,self.card.bounds.size.width,keypadH)];
    pad.backgroundColor=UIColor.tertiarySystemBackgroundColor;
    pad.autoresizingMask=UIViewAutoresizingFlexibleTopMargin|UIViewAutoresizingFlexibleWidth;
    NSArray *rows=@[@"QWERTYUIOP",@"ASDFGHJKL",@"ZXCVBNM"];
    CGFloat padW=pad.bounds.size.width;
    for (NSUInteger r=0;r<rows.count;r++) {
        NSString *row=rows[r];
        CGFloat keyW=(padW-20-(row.length-1)*4)/row.length;
        for (NSUInteger i=0;i<row.length;i++) {
            UIButton *key=[UIButton buttonWithType:UIButtonTypeSystem];
            key.frame=CGRectMake(10+i*(keyW+4),8+r*46,keyW,40);
            [key setTitle:[row substringWithRange:NSMakeRange(i,1)] forState:UIControlStateNormal];
            key.titleLabel.font=[UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
            key.backgroundColor=UIColor.secondarySystemBackgroundColor;
            key.layer.cornerRadius=6;
            [key addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
            [pad addSubview:key];
        }
    }
    // 底部三个功能键：删除一个字符 / 清空 / 收起
    NSArray *titles=@[@"删除",@"清空",@"收起"];
    NSArray *selectors=@[NSStringFromSelector(@selector(deleteKey)),NSStringFromSelector(@selector(clearKey)),NSStringFromSelector(@selector(toggleKeypad))];
    CGFloat fnW=(padW-20-2*6)/3;
    for (NSUInteger i=0;i<3;i++) {
        UIButton *key=[UIButton buttonWithType:UIButtonTypeSystem];
        key.frame=CGRectMake(10+i*(fnW+6),8+3*46,fnW,38);
        [key setTitle:titles[i] forState:UIControlStateNormal];
        key.titleLabel.font=[UIFont systemFontOfSize:15];
        key.backgroundColor=UIColor.systemIndigoColor;
        [key setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        key.layer.cornerRadius=6;
        SEL action=NSSelectorFromString(selectors[i]);
        [key addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
        [pad addSubview:key];
    }
    pad.hidden=YES;
    [self.card addSubview:pad];
    self.keypad=pad;
}
- (void)didMoveToWindow {
    [super didMoveToWindow];
    // 系统键盘要有一个 key window 可挂；面板出现时就提前接管，点输入框时键盘才能起来。
    if (self.systemKeyboard && self.window && !self.window.isKeyWindow) [self.window makeKeyWindow];
}

- (BOOL)textFieldShouldBeginEditing:(UITextField *)field {
    if (self.systemKeyboard) {
        // 键盘只挂到 key window 上，这里临时把 key 拿过来（关闭时系统会自己收回去）。
        if (self.window && !self.window.isKeyWindow) [self.window makeKeyWindow];
        [self buildKeypad]; self.keypad.hidden=YES;
        return YES;
    }
    [self toggleKeypad];
    return NO;   // 不进入系统编辑态，改用自建键盘
}
- (void)toggleKeypad {
    [self buildKeypad];
    BOOL show=self.keypad.hidden;
    self.keypad.hidden=!show;
    CGRect t=self.table.frame;
    CGFloat bottom=self.cardH-54-(show?self.keypad.bounds.size.height:0);
    t.size.height=MAX(80,bottom-t.origin.y);
    self.table.frame=t;
}
- (void)keyTapped:(UIButton *)key {
    NSString *text=self.searchField.text ?: @"";
    self.searchField.text=[text stringByAppendingString:key.titleLabel.text ?: @""];
    [self searchChanged:self.searchField];
}
- (void)deleteKey {
    NSString *text=self.searchField.text ?: @"";
    if (text.length) self.searchField.text=[text substringToIndex:text.length-1];
    [self searchChanged:self.searchField];
}
- (void)clearKey {
    self.searchField.text=@"";
    [self searchChanged:self.searchField];
}
- (void)showIn:(UIView *)host {
    if (!host) return;
    self.frame=host.bounds;
    self.alpha=0;
    [host addSubview:self];
    // 不改窗口的 key 状态：在 SpringBoard 里抢 key 会把桌面带崩（注销）。
    [UIView animateWithDuration:0.18 animations:^{ self.alpha=1; }];
}
- (void)hide { [self removeFromSuperview]; }
- (void)cancelTapped {
    void (^cancel)(void)=self.onCancel;
    [self hide];
    if (cancel) cancel();
}
/* section 结构：有收藏时 0 是收藏，其后是字母分组；没有收藏时全是字母分组。 */
- (NSDictionary *)groupForSection:(NSInteger)section {
    NSInteger index=section-(_starred.count?1:0);
    if (index<0 || index>=(NSInteger)_sections.count) return nil;
    return _sections[(NSUInteger)index];
}
- (NSArray *)appsForSection:(NSInteger)section {
    if (_starred.count && section==0) return _starred;
    NSDictionary *group=[self groupForSection:section];
    return group ? group[@"apps"] : @[];
}
- (void)rebuildStarred {
    NSMutableArray *list=[NSMutableArray array];
    for (NSString *bid in JBSStarredApps()) {
        for (NSDictionary *app in _apps) {
            if ([app[@"id"] isEqualToString:bid]) { [list addObject:app]; break; }
        }
    }
    _starred=list;
}
- (void)searchChanged:(UITextField *)field {
    NSString *query=[field.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSArray *apps=_apps;
    if (query.length) {
        NSString *lower=query.lowercaseString;
        NSPredicate *predicate=[NSPredicate predicateWithBlock:^BOOL(NSDictionary *app,NSDictionary *bindings){
            if ([app[@"name"] localizedCaseInsensitiveContainsString:query]) return YES;
            if ([app[@"id"] localizedCaseInsensitiveContainsString:query]) return YES;
            NSString *initials=app[@"initials"];
            return [initials isKindOfClass:NSString.class] && [initials containsString:lower];
        }];
        apps=[_apps filteredArrayUsingPredicate:predicate];
    }
    _sections=JBSSectionsFromApps(apps);
    [self.table reloadData];
    self.hintLabel.text=query.length
        ? [NSString stringWithFormat:@"找到 %lu 个", (unsigned long)apps.count]
        : @"点应用选择；点右侧星标可收藏，收藏会置顶";
    self.hintLabel.textColor=UIColor.secondaryLabelColor;
}
- (BOOL)textFieldShouldReturn:(UITextField *)field { [field resignFirstResponder]; return YES; }
- (void)starTapped:(UIButton *)button {
    NSString *bid=objc_getAssociatedObject(button,&JBSStarBundleKey);
    if (!bid.length) return;
    JBSToggleStar(bid);
    [self rebuildStarred];
    self.hintLabel.text=JBSIsStarred(bid) ? @"已加入收藏，排在列表最上面" : @"已取消收藏";
    self.hintLabel.textColor=UIColor.secondaryLabelColor;
    [self.table reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv {
    return (NSInteger)_sections.count + (_starred.count?1:0);
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)section {
    if (_starred.count && section==0) return @"收藏";
    NSDictionary *group=[self groupForSection:section];
    return group ? group[@"title"] : nil;
}
- (NSArray<NSString *> *)sectionIndexTitlesForTableView:(UITableView *)tv {
    NSMutableArray *titles=[NSMutableArray array];
    if (_starred.count) [titles addObject:@"★"];
    for (NSDictionary *group in _sections) [titles addObject:group[@"title"]];
    return titles;
}
- (NSInteger)tableView:(UITableView *)tv sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)index {
    return index;
}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)[self appsForSection:section].count;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSString *reuse=@"jbs-app";
    UITableViewCell *cell=[tv dequeueReusableCellWithIdentifier:reuse];
    if (!cell) cell=[[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:reuse];
    NSDictionary *app=[self appsForSection:ip.section][(NSUInteger)ip.row];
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
    if (icon.size.width>44 || icon.size.height>44) {
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(40,40),NO,0);
        [icon drawInRect:CGRectMake(0,0,40,40)];
        UIImage *scaled=UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        if (scaled) icon=scaled;
    }
    cell.imageView.image=icon;
    BOOL chosen=[app[@"id"] isEqualToString:_firstID];
    cell.contentView.alpha=chosen ? 0.45 : 1.0;
    BOOL starred=JBSIsStarred(app[@"id"]);
    UIButton *star=[UIButton buttonWithType:UIButtonTypeSystem];
    star.frame=CGRectMake(0,0,44,44);
    [star setImage:[UIImage systemImageNamed:starred?@"star.fill":@"star"] forState:UIControlStateNormal];
    star.tintColor=starred ? UIColor.systemYellowColor : UIColor.tertiaryLabelColor;
    objc_setAssociatedObject(star,&JBSStarBundleKey,app[@"id"],OBJC_ASSOCIATION_COPY_NONATOMIC);
    [star addTarget:self action:@selector(starTapped:) forControlEvents:UIControlEventTouchUpInside];
    cell.accessoryView=star;
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *app=[self appsForSection:ip.section][(NSUInteger)ip.row];
    NSString *bid=app[@"id"];
    if (self.singlePick) {
        void (^pick)(NSString *,NSString *)=self.onPick;
        [self hide];
        if (pick) pick(bid,nil);
        return;
    }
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
