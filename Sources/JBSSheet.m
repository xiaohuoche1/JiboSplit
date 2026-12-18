#import "JBSSheet.h"
#import "JBSFavorites.h"

/* 模式图标：自己画，避免 SF Symbol 在不同系统版本上缺名字。 */
@interface JBSModeIcon : UIView
@property(nonatomic) BOOL floatingStyle;
@property(nonatomic, strong) UIColor *tint;
@end

@implementation JBSModeIcon
- (void)setFloatingStyle:(BOOL)floatingStyle {
    _floatingStyle = floatingStyle;
    [self setNeedsDisplay];
}
- (void)setTint:(UIColor *)tint {
    _tint = tint;
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    (void)rect;
    UIColor *c = self.tint ?: UIColor.labelColor;
    [c setStroke];
    [c setFill];
    if (!self.floatingStyle) {
        UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(2, 2, 30, 30)
                                                             cornerRadius:8];
        outer.lineWidth = 2.2;
        [outer stroke];
        UIBezierPath *mid = [UIBezierPath bezierPath];
        [mid moveToPoint:CGPointMake(2, 17)];
        [mid addLineToPoint:CGPointMake(32, 17)];
        mid.lineWidth = 2.2;
        [mid stroke];
    } else {
        UIBezierPath *back = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(3, 3, 21, 21)
                                                            cornerRadius:6];
        back.lineWidth = 2.0;
        [back stroke];
        UIBezierPath *front = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(13, 13, 18, 18)
                                                             cornerRadius:5];
        [[c colorWithAlphaComponent:0.16] setFill];
        [front fill];
        front.lineWidth = 2.0;
        [front stroke];
    }
}
@end

@interface JBSSplitSheet () <UITableViewDataSource, UITableViewDelegate>
@property(nonatomic) UIView *dim;
@property(nonatomic) UIView *card;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *subtitleLabel;
@property(nonatomic) UIButton *closeButton;
@property(nonatomic) UIButton *killButton;
@property(nonatomic) UIButton *cancelButton;
@property(nonatomic) UIView *splitTile;
@property(nonatomic) UIView *floatTile;
@property(nonatomic) JBSModeIcon *splitIcon;
@property(nonatomic) JBSModeIcon *floatIcon;
@property(nonatomic) UILabel *splitTitle;
@property(nonatomic) UILabel *floatTitle;
@property(nonatomic) UILabel *splitSub;
@property(nonatomic) UILabel *floatSub;
@property(nonatomic) UIButton *tabFavButton;
@property(nonatomic) UIButton *tabAllButton;
@property(nonatomic) UIView *tabLine;
@property(nonatomic) UITableView *table;
@property(nonatomic) UILabel *bottomHint;
@property(nonatomic) NSInteger tabIndex;                 // 0=收藏 1=全部
@property(nonatomic) NSMutableArray<NSDictionary *> *rows;
@property(nonatomic) NSMutableDictionary<NSString *, UIImage *> *iconCache;
@property(nonatomic) CGFloat cardHeight;
@property(nonatomic) NSInteger lastLaidTabIndex;
@property(nonatomic, copy) NSSet<NSString *> *riskySet;
@property(nonatomic) NSMutableArray<NSString *> *picked;   // 已点选的应用，最多两个
@end

@implementation JBSSplitSheet

+ (instancetype)showIn:(UIView *)host
              floating:(BOOL)floating
             favorites:(NSArray<NSString *> *)favorites
             installed:(NSArray<NSString *> *)installed
          pendingFirst:(NSString *)pendingFirst {
    JBSSplitSheet *sheet = [[JBSSplitSheet alloc] initWithFrame:host.bounds];
    sheet.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    sheet.floatingMode = floating;
    sheet.favorites = favorites ?: @[];
    sheet.installed = installed ?: @[];
    sheet.pendingFirst = pendingFirst;
    if (pendingFirst.length) [sheet.picked addObject:pendingFirst];
    sheet.tabIndex = sheet.favorites.count ? 0 : 1;
    sheet.lastLaidTabIndex = -1;
    [sheet buildUI];
    [sheet reloadRows];
    [host addSubview:sheet];
    [sheet setNeedsLayout];
    [sheet layoutIfNeeded];
    [sheet animateIn];
    return sheet;
}

#pragma mark - 构建

- (UILabel *)label:(NSString *)text size:(CGFloat)size weight:(UIFontWeight)weight color:(UIColor *)color {
    UILabel *l = [UILabel new];
    l.text = text;
    l.font = [UIFont systemFontOfSize:size weight:weight];
    l.textColor = color;
    l.numberOfLines = 1;
    return l;
}

- (void)buildUI {
    self.backgroundColor = UIColor.clearColor;

    self.dim = [[UIView alloc] initWithFrame:self.bounds];
    self.dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.30];
    [self addSubview:self.dim];
    [self.dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(closeTapped:)]];

    self.card = [UIView new];
    self.card.backgroundColor = UIColor.systemBackgroundColor;
    self.card.layer.cornerRadius = 28;
    self.card.layer.cornerCurve = kCACornerCurveContinuous;
    self.card.layer.shadowColor = UIColor.blackColor.CGColor;
    self.card.layer.shadowOpacity = 0.18;
    self.card.layer.shadowRadius = 24;
    self.card.layer.shadowOffset = CGSizeMake(0, 8);
    [self addSubview:self.card];

    UIView *grabber = [UIView new];
    grabber.tag = 101;
    grabber.backgroundColor = [UIColor colorWithWhite:0.5 alpha:0.28];
    grabber.layer.cornerRadius = 2;
    [self.card addSubview:grabber];

    self.titleLabel = [self label:@"季伯分屏" size:23 weight:UIFontWeightBold color:UIColor.labelColor];
    [self.card addSubview:self.titleLabel];

    self.subtitleLabel = [self label:@"选一个应用，和当前画面上下分屏" size:12.5
                              weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    [self.card addSubview:self.subtitleLabel];

    self.closeButton = [self roundButton:@"✕" color:UIColor.secondaryLabelColor
                                 action:@selector(closeTapped:)];
    [self.card addSubview:self.closeButton];
    // 杀进程：把拉起的两个应用结束掉，桌面回到干净状态。
    self.killButton = [self roundButton:@"⏻" color:UIColor.systemRedColor
                                action:@selector(killTapped:)];
    [self.card addSubview:self.killButton];
    // 取消分屏：选了第一个应用却不想继续时，直接收掉会话。
    self.cancelButton = [self roundButton:@"⊘" color:UIColor.systemOrangeColor
                                  action:@selector(cancelSessionTapped:)];
    [self.card addSubview:self.cancelButton];

    self.splitTile = [self tileWithIconFloating:NO action:@selector(splitTileTapped:)];
    self.floatTile = [self tileWithIconFloating:YES action:@selector(floatTileTapped:)];
    [self.card addSubview:self.splitTile];
    [self.card addSubview:self.floatTile];

    self.tabFavButton = [self tabButton:@"收藏" index:0];
    self.tabAllButton = [self tabButton:@"全部" index:1];
    [self.card addSubview:self.tabFavButton];
    [self.card addSubview:self.tabAllButton];

    self.tabLine = [UIView new];
    self.tabLine.backgroundColor = UIColor.systemBlueColor;
    self.tabLine.layer.cornerRadius = 1.5;
    [self.card addSubview:self.tabLine];

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.backgroundColor = UIColor.clearColor;
    self.table.separatorInset = UIEdgeInsetsMake(0, 60, 0, 0);
    self.table.separatorColor = UIColor.separatorColor;
    self.table.rowHeight = 56;
    self.table.showsVerticalScrollIndicator = YES;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.contentInset = UIEdgeInsetsMake(0, 0, 4, 0);
    [self.card addSubview:self.table];

    self.bottomHint = [self label:@"点应用直接开始 · 点空白处收起" size:11 weight:UIFontWeightRegular
                            color:UIColor.tertiaryLabelColor];
    self.bottomHint.textAlignment = NSTextAlignmentCenter;
    [self.card addSubview:self.bottomHint];

    self.iconCache = [NSMutableDictionary dictionary];
    [self refreshSelection];
}

- (UIButton *)roundButton:(NSString *)title color:(UIColor *)color action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:color forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    b.backgroundColor = UIColor.tertiarySystemFillColor;
    b.layer.cornerRadius = 15;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIButton *)tabButton:(NSString *)title index:(NSInteger)index {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = 400 + index;
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIView *)tileWithIconFloating:(BOOL)floating action:(SEL)action {
    UIView *tile = [UIView new];
    tile.layer.cornerRadius = 16;
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    tile.layer.borderWidth = 0.6;
    tile.backgroundColor = UIColor.secondarySystemBackgroundColor;
    tile.layer.borderColor = UIColor.separatorColor.CGColor;
    [tile addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:action]];

    JBSModeIcon *icon = [[JBSModeIcon alloc] initWithFrame:CGRectMake(0, 0, 34, 34)];
    icon.backgroundColor = UIColor.clearColor;
    icon.opaque = NO;
    icon.floatingStyle = floating;
    icon.tag = 201;
    [tile addSubview:icon];

    UILabel *title = [self label:(floating ? @"悬浮小窗" : @"上下分屏") size:14 weight:UIFontWeightSemibold
                           color:UIColor.labelColor];
    title.textAlignment = NSTextAlignmentCenter;
    title.tag = 202;
    [tile addSubview:title];

    UILabel *sub = [self label:(floating ? @"随手打开，用完收起" : @"两边同时看，轻松对照")
                          size:10.5 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    sub.textAlignment = NSTextAlignmentCenter;
    sub.tag = 203;
    [tile addSubview:sub];

    if (floating) {
        self.floatIcon = icon; self.floatTitle = title; self.floatSub = sub;
    } else {
        self.splitIcon = icon; self.splitTitle = title; self.splitSub = sub;
    }
    return tile;
}

#pragma mark - 布局

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat cardW = w - 24;
    CGFloat cardH = MIN(h - 92, 604);
    self.cardHeight = cardH;
    self.card.frame = CGRectMake(12, h - cardH - 12, cardW, cardH);

    UIView *grabber = [self.card viewWithTag:101];
    grabber.frame = CGRectMake((cardW - 40) / 2, 8, 40, 4);

    CGFloat btn = 30, gap = 8;
    CGFloat right = cardW - 18 - btn;
    self.titleLabel.frame = CGRectMake(20, 20, right - 20 - 8, 28);
    self.subtitleLabel.frame = CGRectMake(20, 50, right - 20 - 8, 17);
    self.closeButton.frame = CGRectMake(right, 18, btn, btn);
    self.killButton.frame = CGRectMake(right - (btn + gap), 18, btn, btn);
    self.cancelButton.frame = CGRectMake(right - 2 * (btn + gap), 18, btn, btn);

    CGFloat tileGap = 10;
    CGFloat tileW = (cardW - 32 - tileGap) / 2;
    self.splitTile.frame = CGRectMake(16, 80, tileW, 114);
    self.floatTile.frame = CGRectMake(16 + tileW + tileGap, 80, tileW, 114);

    for (UIView *tile in @[self.splitTile, self.floatTile]) {
        CGFloat tw = tile.bounds.size.width;
        [[tile viewWithTag:201] setFrame:CGRectMake((tw - 34) / 2, 14, 34, 34)];
        [[tile viewWithTag:202] setFrame:CGRectMake(0, 58, tw, 18)];
        [[tile viewWithTag:203] setFrame:CGRectMake(0, 80, tw, 15)];
    }

    CGFloat tabY = 206;
    CGFloat tabW = (cardW - 32) / 2;
    self.tabFavButton.frame = CGRectMake(16, tabY, tabW, 34);
    self.tabAllButton.frame = CGRectMake(16 + tabW, tabY, tabW, 34);
    CGFloat lineW = 22;
    CGFloat lineX = (self.tabIndex == 0) ? 16 + (tabW - lineW) / 2 : 16 + tabW + (tabW - lineW) / 2;
    self.tabLine.frame = CGRectMake(lineX, tabY + 30, lineW, 3);

    self.table.frame = CGRectMake(0, 246, cardW, cardH - 246 - 30);
    self.bottomHint.frame = CGRectMake(0, cardH - 24, cardW, 15);
    self.dim.frame = self.bounds;
    self.lastLaidTabIndex = self.tabIndex;
}

#pragma mark - 数据

- (NSMutableArray<NSString *> *)picked {
    if (!_picked) _picked = [NSMutableArray array];
    return _picked;
}

- (void)reloadRows {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    NSArray<NSString *> *ids = (self.tabIndex == 0) ? self.favorites : self.installed;
    NSSet<NSString *> *known = [NSSet setWithArray:self.installed];
    for (NSString *bid in ids) {
        if (![bid isKindOfClass:NSString.class] || !bid.length) continue;
        if (![known containsObject:bid]) continue;      // 已卸载的收藏不显示
        NSString *name = JBSAppDisplayName(bid);
        if (!name.length || [name isEqualToString:bid]) continue;
        [rows addObject:@{@"id":bid, @"name":name}];
    }
    self.rows = rows;
    self.riskySet = [NSSet setWithArray:JBSRiskyApps()];

    UILabel *empty = nil;
    if (!rows.count) {
        empty = [self label:(self.tabIndex == 0 ? @"还没有收藏的应用\n在「全部」里点右侧 ★ 收藏"
                                                : @"没有读到已安装应用")
                      size:13 weight:UIFontWeightRegular color:UIColor.tertiaryLabelColor];
        empty.numberOfLines = 0;
        empty.textAlignment = NSTextAlignmentCenter;
        empty.frame = CGRectMake(0, 0, 240, 80);
    }
    self.table.backgroundView = empty;
    [self.table reloadData];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.rows.count;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    static NSString *reuse = @"jbs-sheet-app";
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:reuse];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuse];
        cell.backgroundColor = UIColor.clearColor;
        cell.textLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        UIButton *star = [UIButton buttonWithType:UIButtonTypeSystem];
        star.tag = 500;
        star.frame = CGRectMake(0, 0, 40, 40);
        [star addTarget:self action:@selector(starTapped:) forControlEvents:UIControlEventTouchUpInside];
        cell.accessoryView = star;
    }
    NSDictionary *app = self.rows[(NSUInteger)ip.row];
    NSString *bid = app[@"id"];
    BOOL chosen = [self.picked containsObject:bid];
    BOOL risky = [self.riskySet containsObject:bid];
    NSString *name = app[@"name"];
    if (risky) name = [name stringByAppendingString:@" ⚠"];
    cell.textLabel.text = name;
    cell.textLabel.textColor = chosen ? UIColor.systemBlueColor : UIColor.labelColor;
    cell.textLabel.font = [UIFont systemFontOfSize:15 weight:(chosen ? UIFontWeightSemibold : UIFontWeightRegular)];
    cell.backgroundColor = chosen ? [UIColor.systemBlueColor colorWithAlphaComponent:0.08] : UIColor.clearColor;
    // 选中行左边缘一条蓝条，一眼看出选没选上。
    UIView *bar = [cell.contentView viewWithTag:701];
    if (!bar) {
        bar = [[UIView alloc] initWithFrame:CGRectMake(0, 8, 3, 32)];
        bar.tag = 701;
        bar.backgroundColor = UIColor.systemBlueColor;
        bar.layer.cornerRadius = 1.5;
        bar.userInteractionEnabled = NO;
        [cell.contentView addSubview:bar];
    }
    bar.hidden = !chosen;

    UIImage *icon = self.iconCache[bid];
    if (!icon) {
        icon = JBSAppIconImage(bid) ?: JBSLetterIconImage(app[@"name"]);
        if (icon) self.iconCache[bid] = icon;
    }
    if (icon.size.width > 34 || icon.size.height > 34) {
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(30, 30), NO, 0);
        [icon drawInRect:CGRectMake(0, 0, 30, 30)];
        UIImage *scaled = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        if (scaled) icon = scaled;
    }
    cell.imageView.image = icon;

    BOOL starred = JBSIsStarred(bid);
    UIButton *star = (UIButton *)cell.accessoryView;
    [star setImage:[UIImage systemImageNamed:(starred ? @"star.fill" : @"star")] forState:UIControlStateNormal];
    star.tintColor = starred ? UIColor.systemYellowColor : UIColor.tertiaryLabelColor;
    star.accessibilityIdentifier = bid;   // 点击时靠这个拿 bundle id
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *app = self.rows[(NSUInteger)ip.row];
    NSString *bid = app[@"id"];
    if (!bid.length) return;
    if (self.floatingMode) {
        // 悬浮小窗只要一个应用：点谁就是谁。
        if (self.onPickApp) self.onPickApp(bid, YES);
        [self dismiss];
        return;
    }
    if ([self.picked containsObject:bid]) {          // 再点一下取消
        [self.picked removeObject:bid];
        self.pendingFirst = self.picked.firstObject;
        [self refreshSelection];
        [self.table reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
        if (self.onPendingFirst) self.onPendingFirst(self.pendingFirst);
        return;
    }
    if (self.picked.count >= 2) {                    // 已经两个了，先取消一个
        self.bottomHint.text = @"已经选了两个，再点一下可取消";
        self.bottomHint.textColor = UIColor.systemOrangeColor;
        return;
    }
    [self.picked addObject:bid];
    self.pendingFirst = self.picked.firstObject;
    [self refreshSelection];
    [self.table reloadRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationNone];
    if (self.onPendingFirst) self.onPendingFirst(self.pendingFirst);
    if (self.picked.count == 2) {
        // 让勾选先露一下再开分屏，不然看着像没点上。
        __weak typeof(self) weak = self;
        NSString *b = self.picked[1];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            typeof(self) s = weak; if (!s) return;
            if (s.picked.count < 2) return;
            if (s.onPickApp) s.onPickApp(b, NO);
            [s dismiss];
        });
    }
}

- (void)starTapped:(UIButton *)sender {
    NSString *bid = sender.accessibilityIdentifier;
    if (!bid.length) return;
    BOOL wasStarred = JBSIsStarred(bid);
    JBSToggleStar(bid);
    self.favorites = JBSStarredApps();
    UIImage *image = [UIImage systemImageNamed:(wasStarred ? @"star" : @"star.fill")];
    [sender setImage:image forState:UIControlStateNormal];
    sender.tintColor = wasStarred ? UIColor.tertiaryLabelColor : UIColor.systemYellowColor;
    if (self.tabIndex == 0 && wasStarred) {
        // 在收藏页取消收藏：把这一行轻轻去掉，不整表重绘。
        NSInteger row = -1;
        for (NSUInteger i = 0; i < self.rows.count; i++)
            if ([self.rows[i][@"id"] isEqualToString:bid]) { row = (NSInteger)i; break; }
        if (row >= 0) {
            [self.rows removeObjectAtIndex:(NSUInteger)row];
            [self.table deleteRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:row inSection:0]]
                              withRowAnimation:UITableViewRowAnimationFade];
            if (!self.rows.count) [self reloadRows];
        }
    }
}

#pragma mark - 交互

- (void)tabTapped:(UIButton *)sender {
    NSInteger index = sender.tag - 400;
    if (index == self.tabIndex) return;
    self.tabIndex = index;
    [self refreshSelection];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self reloadRows];
}

- (void)refreshSelection {
    UIColor *accent = UIColor.systemBlueColor;
    for (UIView *tile in @[self.splitTile, self.floatTile]) {
        BOOL selected = (tile == self.splitTile) ? !self.floatingMode : self.floatingMode;
        tile.backgroundColor = selected ? [accent colorWithAlphaComponent:0.10]
                                        : UIColor.secondarySystemBackgroundColor;
        tile.layer.borderColor = selected ? accent.CGColor : UIColor.separatorColor.CGColor;
        tile.layer.borderWidth = selected ? 1.5 : 0.6;
    }
    self.splitIcon.tint = self.floatingMode ? UIColor.labelColor : accent;
    self.floatIcon.tint = self.floatingMode ? accent : UIColor.labelColor;
    self.splitTitle.textColor = self.floatingMode ? UIColor.labelColor : accent;
    self.floatTitle.textColor = self.floatingMode ? accent : UIColor.labelColor;
    [self.splitIcon setNeedsDisplay];
    [self.floatIcon setNeedsDisplay];

    self.tabFavButton.titleLabel.font = [UIFont systemFontOfSize:14
                                            weight:(self.tabIndex == 0) ? UIFontWeightBold : UIFontWeightMedium];
    self.tabAllButton.titleLabel.font = [UIFont systemFontOfSize:14
                                            weight:(self.tabIndex == 1) ? UIFontWeightBold : UIFontWeightMedium];
    [self.tabFavButton setTitleColor:(self.tabIndex == 0) ? UIColor.labelColor : UIColor.secondaryLabelColor
                            forState:UIControlStateNormal];
    [self.tabAllButton setTitleColor:(self.tabIndex == 1) ? UIColor.labelColor : UIColor.secondaryLabelColor
                            forState:UIControlStateNormal];

    if (self.picked.count >= 2) {
        self.subtitleLabel.text = @"已选两个应用，正在分屏…";
    } else if (self.picked.count == 1) {
        self.subtitleLabel.text = [NSString stringWithFormat:@"已选 1/2：%@，再点一个应用",
                                   JBSAppDisplayName(self.picked.firstObject)];
    } else {
        self.subtitleLabel.text = self.floatingMode ? @"选一个应用，以小窗浮在桌面上"
                                                    : @"选一个应用，和当前画面上下分屏";
    }
    // 只有页签/副标题变了才重排，单纯点选不再整块重绘（否则会闪）。
    if (self.tabIndex != self.lastLaidTabIndex) {
        self.lastLaidTabIndex = self.tabIndex;
        [self setNeedsLayout];
    }
}

- (void)splitTileTapped:(UITapGestureRecognizer *)g {
    if (self.floatingMode) {
        self.floatingMode = NO;
        [self refreshSelection];
        if (self.onModeChange) self.onModeChange(NO);
    }
}

- (void)floatTileTapped:(UITapGestureRecognizer *)g {
    if (!self.floatingMode) {
        self.floatingMode = YES;
        [self refreshSelection];
        if (self.onModeChange) self.onModeChange(YES);
    }
}

- (void)killTapped:(id)sender {
    if (self.onKill) self.onKill();
    [self dismiss];
}

- (void)cancelSessionTapped:(id)sender {
    if (self.onCancelSession) self.onCancelSession();
    [self dismiss];
}

- (void)closeTapped:(id)sender {
    (void)sender;
    [self dismiss];
}

- (void)dismiss {
    if (self.onClose) self.onClose();
    [UIView animateWithDuration:0.2 animations:^{
        self.card.transform = CGAffineTransformMakeTranslation(0, 60);
        self.card.alpha = 0;
        self.dim.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

- (void)animateIn {
    self.dim.alpha = 0;
    self.card.transform = CGAffineTransformMakeTranslation(0, 70);
    self.card.alpha = 0;
    [UIView animateWithDuration:0.34 delay:0 usingSpringWithDamping:0.86 initialSpringVelocity:0.3
                        options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.dim.alpha = 1;
        self.card.transform = CGAffineTransformIdentity;
        self.card.alpha = 1;
    } completion:nil];
}

@end
