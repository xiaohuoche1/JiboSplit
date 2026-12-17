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
        UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(2, 2, 36, 36)
                                                             cornerRadius:9];
        outer.lineWidth = 2.4;
        [outer stroke];
        UIBezierPath *mid = [UIBezierPath bezierPath];
        [mid moveToPoint:CGPointMake(2, 20)];
        [mid addLineToPoint:CGPointMake(38, 20)];
        mid.lineWidth = 2.4;
        [mid stroke];
    } else {
        UIBezierPath *back = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(3, 3, 25, 25)
                                                            cornerRadius:7];
        back.lineWidth = 2.2;
        [back stroke];
        UIBezierPath *front = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(15, 15, 22, 22)
                                                             cornerRadius:6];
        [[c colorWithAlphaComponent:0.16] setFill];
        [front fill];
        front.lineWidth = 2.2;
        [front stroke];
    }
}
@end

@interface JBSSplitSheet () <UIGestureRecognizerDelegate>
@property(nonatomic) UIView *dim;
@property(nonatomic) UIView *card;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *subtitleLabel;
@property(nonatomic) UIButton *closeButton;
@property(nonatomic) UIView *splitTile;
@property(nonatomic) UIView *floatTile;
@property(nonatomic) JBSModeIcon *splitIcon;
@property(nonatomic) JBSModeIcon *floatIcon;
@property(nonatomic) UILabel *splitTitle;
@property(nonatomic) UILabel *floatTitle;
@property(nonatomic) UILabel *splitSub;
@property(nonatomic) UILabel *floatSub;
@property(nonatomic) UILabel *recentTitle;
@property(nonatomic) UILabel *recentHint;
@property(nonatomic) UILabel *bottomHint;
@property(nonatomic) NSMutableArray<UIView *> *appTiles;
@end

@implementation JBSSplitSheet

+ (instancetype)showIn:(UIView *)host floating:(BOOL)floating recent:(NSArray<NSString *> *)recent {
    JBSSplitSheet *sheet = [[JBSSplitSheet alloc] initWithFrame:host.bounds];
    sheet.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    sheet.floatingMode = floating;
    sheet.recentApps = recent ?: @[];
    [sheet buildUI];
    [host addSubview:sheet];
    [sheet layoutSubviews];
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

    self.titleLabel = [self label:@"季伯分屏" size:24 weight:UIFontWeightBold color:UIColor.labelColor];
    [self.card addSubview:self.titleLabel];

    self.subtitleLabel = [self label:@"保留当前应用，再打开一个新窗口" size:13 weight:UIFontWeightRegular
                               color:UIColor.secondaryLabelColor];
    [self.card addSubview:self.subtitleLabel];

    self.closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.closeButton setTitle:@"✕" forState:UIControlStateNormal];
    self.closeButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    self.closeButton.backgroundColor = UIColor.tertiarySystemFillColor;
    self.closeButton.layer.cornerRadius = 16;
    [self.closeButton addTarget:self action:@selector(closeTapped:)
               forControlEvents:UIControlEventTouchUpInside];
    [self.card addSubview:self.closeButton];

    self.splitTile = [self tileWithIconFloating:NO action:@selector(splitTileTapped:)];
    self.floatTile = [self tileWithIconFloating:YES action:@selector(floatTileTapped:)];
    [self.card addSubview:self.splitTile];
    [self.card addSubview:self.floatTile];

    self.recentTitle = [self label:@"最近使用" size:12 weight:UIFontWeightMedium color:UIColor.secondaryLabelColor];
    [self.card addSubview:self.recentTitle];

    self.recentHint = [self label:@"先选模式，再选应用" size:11 weight:UIFontWeightRegular
                            color:UIColor.tertiaryLabelColor];
    self.recentHint.textAlignment = NSTextAlignmentRight;
    [self.card addSubview:self.recentHint];

    self.appTiles = [NSMutableArray array];
    for (NSInteger i = 0; i < 4; i++) {
        UIView *tile = [self appTileAtIndex:i];
        [self.appTiles addObject:tile];
        [self.card addSubview:tile];
    }

    self.bottomHint = [self label:@"轻点空白处收起" size:11 weight:UIFontWeightRegular
                            color:UIColor.tertiaryLabelColor];
    self.bottomHint.textAlignment = NSTextAlignmentCenter;
    [self.card addSubview:self.bottomHint];

    [self refreshSelection];
}

- (UIView *)tileWithIconFloating:(BOOL)floating action:(SEL)action {
    UIView *tile = [UIView new];
    tile.layer.cornerRadius = 18;
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    tile.layer.borderWidth = 0.6;
    tile.backgroundColor = UIColor.secondarySystemBackgroundColor;
    tile.layer.borderColor = UIColor.separatorColor.CGColor;
    [tile addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:action]];

    JBSModeIcon *icon = [[JBSModeIcon alloc] initWithFrame:CGRectMake(0, 0, 40, 40)];
    icon.backgroundColor = UIColor.clearColor;
    icon.opaque = NO;
    icon.floatingStyle = floating;
    icon.tag = 201;
    [tile addSubview:icon];

    UILabel *title = [self label:(floating ? @"悬浮小窗" : @"上下分屏") size:15 weight:UIFontWeightSemibold
                           color:UIColor.labelColor];
    title.textAlignment = NSTextAlignmentCenter;
    title.tag = 202;
    [tile addSubview:title];

    UILabel *sub = [self label:(floating ? @"随手打开，用完收起" : @"两边同时看，轻松对照")
                          size:11 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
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

- (UIView *)appTileAtIndex:(NSInteger)index {
    UIButton *tile = [UIButton buttonWithType:UIButtonTypeCustom];
    tile.tag = 300 + index;
    tile.backgroundColor = UIColor.clearColor;

    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectZero];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.layer.cornerRadius = 13;
    icon.layer.cornerCurve = kCACornerCurveContinuous;
    icon.clipsToBounds = YES;
    icon.tag = 301;
    [tile addSubview:icon];

    UILabel *name = [self label:@"" size:11 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    name.textAlignment = NSTextAlignmentCenter;
    name.tag = 302;
    [tile addSubview:name];

    NSString *bundle = index < (NSInteger)self.recentApps.count ? self.recentApps[index] : nil;
    UIImage *image = bundle.length ? JBSAppIconImage(bundle) : nil;
    if (image) {
        icon.image = image;
        name.text = JBSAppDisplayName(bundle);
    } else if (bundle.length) {
        icon.backgroundColor = UIColor.tertiarySystemFillColor;
        name.text = JBSAppDisplayName(bundle);
    } else {
        icon.backgroundColor = UIColor.quaternarySystemFillColor;
        icon.image = nil;
        name.text = @"";
    }
    if (bundle.length) {
        [tile addTarget:self action:@selector(appTileTapped:) forControlEvents:UIControlEventTouchUpInside];
    } else {
        tile.enabled = NO;
        tile.alpha = 0.45;
    }
    return tile;
}

#pragma mark - 布局

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat cardW = w - 24;
    CGFloat cardH = 402;
    CGFloat cardY = self.bounds.size.height - cardH - 12;
    self.card.frame = CGRectMake(12, cardY, cardW, cardH);

    UIView *grabber = [self.card viewWithTag:101];
    grabber.frame = CGRectMake((cardW - 40) / 2, 8, 40, 4);

    self.titleLabel.frame = CGRectMake(20, 24, cardW - 90, 30);
    self.subtitleLabel.frame = CGRectMake(20, 56, cardW - 40, 18);
    self.closeButton.frame = CGRectMake(cardW - 20 - 32, 22, 32, 32);

    CGFloat tileGap = 10;
    CGFloat tileW = (cardW - 32 - tileGap) / 2;
    self.splitTile.frame = CGRectMake(16, 100, tileW, 136);
    self.floatTile.frame = CGRectMake(16 + tileW + tileGap, 100, tileW, 136);

    for (UIView *tile in @[self.splitTile, self.floatTile]) {
        CGFloat tw = tile.bounds.size.width;
        [[tile viewWithTag:201] setFrame:CGRectMake((tw - 40) / 2, 18, 40, 40)];
        [[tile viewWithTag:202] setFrame:CGRectMake(0, 72, tw, 20)];
        [[tile viewWithTag:203] setFrame:CGRectMake(0, 94, tw, 16)];
    }

    self.recentTitle.frame = CGRectMake(20, 256, 120, 16);
    self.recentHint.frame = CGRectMake(cardW - 20 - 160, 256, 160, 16);

    CGFloat slot = (cardW - 32) / 4;
    for (NSInteger i = 0; i < 4; i++) {
        UIView *tile = self.appTiles[i];
        tile.frame = CGRectMake(16 + slot * i, 282, slot, 84);
        UIImageView *icon = [tile viewWithTag:301];
        icon.frame = CGRectMake((slot - 54) / 2, 0, 54, 54);
        UILabel *name = [tile viewWithTag:302];
        name.frame = CGRectMake(2, 58, slot - 4, 16);
    }

    self.bottomHint.frame = CGRectMake(0, cardH - 26, cardW, 16);
    self.dim.frame = self.bounds;
}

#pragma mark - 状态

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

- (void)appTileTapped:(UIButton *)sender {
    NSInteger index = sender.tag - 300;
    if (index < 0 || index >= (NSInteger)self.recentApps.count) return;
    NSString *bundle = self.recentApps[index];
    if (!bundle.length) return;
    BOOL floating = self.floatingMode;
    if (self.onPickApp) self.onPickApp(bundle, floating);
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
