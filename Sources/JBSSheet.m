#import "JBSSheet.h"
#import "JBSFavorites.h"
#import "JBSNotice.h"

/* 模式图标：自己画，避免 SF Symbol 在不同系统版本上缺名字。 */
@interface JBSModeIcon : UIView
@property(nonatomic) NSInteger style;   // 0 上下分屏 / 1 悬浮小窗 / 2 全屏打开
@property(nonatomic, strong) UIColor *tint;
@end

@implementation JBSModeIcon
- (void)setStyle:(NSInteger)style {
    if (_style == style) return;
    _style = style;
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
    if (self.style == 0) {
        UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(2, 2, 30, 30)
                                                             cornerRadius:8];
        outer.lineWidth = 2.2;
        [outer stroke];
        UIBezierPath *mid = [UIBezierPath bezierPath];
        [mid moveToPoint:CGPointMake(2, 17)];
        [mid addLineToPoint:CGPointMake(32, 17)];
        mid.lineWidth = 2.2;
        [mid stroke];
    } else if (self.style == 1) {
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
    } else {
        // 全屏打开：外框 + 右上角朝外的箭头
        UIBezierPath *outer = [UIBezierPath bezierPathWithRoundedRect:CGRectMake(2, 2, 30, 30)
                                                             cornerRadius:8];
        outer.lineWidth = 2.2;
        [outer stroke];
        UIBezierPath *shaft = [UIBezierPath bezierPath];
        [shaft moveToPoint:CGPointMake(13, 21)];
        [shaft addLineToPoint:CGPointMake(22, 12)];
        shaft.lineWidth = 2.2;
        [shaft stroke];
        UIBezierPath *head = [UIBezierPath bezierPath];
        [head moveToPoint:CGPointMake(15, 11)];
        [head addLineToPoint:CGPointMake(23, 11)];
        [head addLineToPoint:CGPointMake(23, 19)];
        head.lineWidth = 2.2;
        [head stroke];
    }
}
@end

/* 右上角那三颗。不用 UIButton 的 image+title 组合：
 * iOS 15 起按钮会自己套一层 configuration，内边距和字号不再完全听 setTitle 的，
 * 结果就是"搜索/结束/关闭"被撑得又大又歪。这里自己画，尺寸只认外部给的 frame。 */
@interface JBSTinyPill : UIView
@property(nonatomic) UIImageView *iconView;
@property(nonatomic) UILabel *textLabel;
@property(nonatomic) SEL action;
@property(nonatomic, weak) id target;
+ (instancetype)pillWithSymbol:(NSString *)symbol title:(NSString *)title color:(UIColor *)color;
- (void)setSymbol:(NSString *)symbol title:(NSString *)title;
- (void)addTarget:(id)target action:(SEL)action;
@end

@implementation JBSTinyPill

+ (instancetype)pillWithSymbol:(NSString *)symbol title:(NSString *)title color:(UIColor *)color {
    JBSTinyPill *pill = [JBSTinyPill new];
    pill.backgroundColor = [UIColor colorWithWhite:0.955 alpha:1];
    pill.layer.cornerRadius = 12;
    pill.layer.cornerCurve = kCACornerCurveContinuous;
    pill.layer.borderWidth = 0.8;
    pill.layer.borderColor = [UIColor colorWithWhite:0 alpha:0.07].CGColor;
    pill.userInteractionEnabled = YES;
    pill.clipsToBounds = YES;   // 内容不许溢出胶囊

    pill.iconView = [UIImageView new];
    pill.iconView.contentMode = UIViewContentModeScaleAspectFit;
    pill.iconView.tintColor = color;
    [pill addSubview:pill.iconView];

    pill.textLabel = [UILabel new];
    pill.textLabel.font = [UIFont systemFontOfSize:10 weight:UIFontWeightMedium];
    pill.textLabel.textColor = color;
    [pill addSubview:pill.textLabel];

    [pill setSymbol:symbol title:title];
    [pill addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:pill
                                                                     action:@selector(handleTap)]];
    return pill;
}

- (void)setSymbol:(NSString *)symbol title:(NSString *)title {
    self.iconView.image = [[UIImage systemImageNamed:symbol]
                           imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    self.textLabel.text = title;
    [self setNeedsLayout];
}

- (void)addTarget:(id)target action:(SEL)action {
    self.target = target;
    self.action = action;
}

- (void)handleTap {
    if (!self.target || !self.action) return;
    IMP imp = [self.target methodForSelector:self.action];
    if (!imp) return;
    void (*fn)(id, SEL, id) = (void (*)(id, SEL, id))imp;
    fn(self.target, self.action, self);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.bounds.size.height, w = self.bounds.size.width;
    if (h < 8 || w < 8) return;
    CGFloat icon = MIN(11, h - 9);
    [self.textLabel sizeToFit];
    CGFloat textW = self.textLabel.bounds.size.width;
    CGFloat total = icon + 3 + textW;
    CGFloat x = (w - total) / 2;
    self.iconView.frame = CGRectMake(x, (h - icon) / 2, icon, icon);
    self.textLabel.frame = CGRectMake(x + icon + 3, 0, textW, h);
}

@end


/* ==================== 液态玻璃底板 ====================
 * 注入层没有实时模糊可用（UIVisualEffectView 在 SpringBoard 里会材质不刷新、发白），
 * 玻璃质感只能靠三层叠加做出观感：
 *   · tint  —— 上亮下暗的乳白渐变，替代纯色底
 *   · sheen —— 顶面一条斜向高光，光从玻璃表面扫过
 *   · rim   —— 1.6pt 渐变描边，上沿最亮、侧边渐隐，模拟边缘折射
 * 子视图都加在图层之上，不影响交互。
 */
@interface JBSGlassPane : UIView
@property(nonatomic) CGFloat glassRadius;
@property(nonatomic) BOOL topSheen;
@property(nonatomic) BOOL deepGlass;   // 厚玻璃：加底光、内暗边，适合大块面板与模式卡
- (void)setGlassColors:(NSArray<UIColor *> *)colors;
@end

@implementation JBSGlassPane {
    CAGradientLayer *_tint;
    CAGradientLayer *_bleed;
    CAGradientLayer *_caustic;
    CAGradientLayer *_sheen;
    CAGradientLayer *_rim;
    CAGradientLayer *_edgeShade;
    CAShapeLayer *_rimMask;
    CAShapeLayer *_edgeMask;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;

        _tint = [CAGradientLayer layer];
        _tint.startPoint = CGPointMake(0.05, 0);
        _tint.endPoint = CGPointMake(0.95, 1);
        _tint.colors = @[(id)[UIColor colorWithWhite:0.99 alpha:1].CGColor,
                         (id)[UIColor colorWithWhite:0.95 alpha:1].CGColor];
        [self.layer addSublayer:_tint];

        // 玻璃会把环境色吸进来一点：左下偏冷蓝、右上偏暖白，很淡，只是让白不那么死。
        _bleed = [CAGradientLayer layer];
        _bleed.startPoint = CGPointMake(0, 1);
        _bleed.endPoint = CGPointMake(1, 0);
        _bleed.colors = @[(id)[UIColor colorWithRed:0.62 green:0.74 blue:1.0 alpha:0.16].CGColor,
                          (id)[UIColor colorWithWhite:1 alpha:0].CGColor,
                          (id)[UIColor colorWithRed:1.0 green:0.86 blue:0.66 alpha:0.10].CGColor];
        _bleed.locations = @[@0, @0.5, @1];
        [self.layer addSublayer:_bleed];

        // 底光：厚玻璃底部会把光聚起来，一道很淡的亮带。
        _caustic = [CAGradientLayer layer];
        _caustic.startPoint = CGPointMake(0.5, 0);
        _caustic.endPoint = CGPointMake(0.5, 1);
        _caustic.colors = @[(id)[UIColor colorWithWhite:1 alpha:0].CGColor,
                            (id)[UIColor colorWithWhite:1 alpha:0.12].CGColor,
                            (id)[UIColor colorWithWhite:1 alpha:0.34].CGColor];
        _caustic.locations = @[@0.62, @0.88, @1];
        _caustic.hidden = YES;
        [self.layer addSublayer:_caustic];

        _sheen = [CAGradientLayer layer];
        _sheen.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.62].CGColor,
                          (id)[UIColor colorWithWhite:1 alpha:0.12].CGColor,
                          (id)[UIColor colorWithWhite:1 alpha:0].CGColor];
        _sheen.locations = @[@0, @0.42, @1];
        _sheen.hidden = YES;
        [self.layer addSublayer:_sheen];

        // 内暗边：玻璃厚度的"影子"，白底上全靠它把边缘压出来。
        _edgeShade = [CAGradientLayer layer];
        _edgeShade.startPoint = CGPointMake(0, 0);
        _edgeShade.endPoint = CGPointMake(1, 1);
        _edgeShade.colors = @[(id)[UIColor colorWithWhite:0.2 alpha:0.10].CGColor,
                              (id)[UIColor colorWithWhite:0.2 alpha:0.03].CGColor,
                              (id)[UIColor colorWithWhite:0.2 alpha:0.13].CGColor];
        _edgeMask = [CAShapeLayer layer];
        _edgeMask.fillColor = UIColor.clearColor.CGColor;
        _edgeMask.strokeColor = UIColor.whiteColor.CGColor;
        _edgeMask.lineWidth = 3.0;
        _edgeShade.mask = _edgeMask;
        [self.layer addSublayer:_edgeShade];

        // 折射亮边：上沿最亮，两侧几乎消失，底部回一点。
        _rim = [CAGradientLayer layer];
        _rim.startPoint = CGPointMake(0, 0);
        _rim.endPoint = CGPointMake(1, 1);
        _rim.colors = @[(id)[UIColor colorWithWhite:1 alpha:1.0].CGColor,
                        (id)[UIColor colorWithWhite:1 alpha:0.06].CGColor,
                        (id)[UIColor colorWithWhite:1 alpha:0.55].CGColor];
        _rimMask = [CAShapeLayer layer];
        _rimMask.fillColor = UIColor.clearColor.CGColor;
        _rimMask.strokeColor = UIColor.whiteColor.CGColor;
        _rimMask.lineWidth = 1.6;
        _rim.mask = _rimMask;
        [self.layer addSublayer:_rim];
    }
    return self;
}

- (void)setGlassRadius:(CGFloat)glassRadius {
    _glassRadius = glassRadius;
    [self setNeedsLayout];
}

- (void)setTopSheen:(BOOL)topSheen {
    _topSheen = topSheen;
    _sheen.hidden = !topSheen;
    [self setNeedsLayout];
}

- (void)setDeepGlass:(BOOL)deepGlass {
    _deepGlass = deepGlass;
    _caustic.hidden = !deepGlass;
    [self setNeedsLayout];
}

- (void)setGlassColors:(NSArray<UIColor *> *)colors {
    NSMutableArray *cg = [NSMutableArray array];
    for (UIColor *c in colors) [cg addObject:(id)c.CGColor];
    _tint.colors = cg;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGFloat r = _glassRadius > 0 ? _glassRadius : 14;
    CGRect bounds = self.bounds;
    _tint.frame = bounds;
    _tint.cornerRadius = r;
    _tint.cornerCurve = kCACornerCurveContinuous;
    _bleed.frame = bounds;
    _bleed.cornerRadius = r;
    _bleed.cornerCurve = kCACornerCurveContinuous;
    _caustic.frame = bounds;
    _caustic.cornerRadius = r;
    _caustic.cornerCurve = kCACornerCurveContinuous;
    _edgeShade.frame = bounds;
    _edgeMask.frame = bounds;
    _edgeMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 1.5, 1.5)
                                               cornerRadius:MAX(0, r - 1.5)].CGPath;
    _rim.frame = bounds;
    _rimMask.frame = bounds;
    _rimMask.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 0.8, 0.8)
                                               cornerRadius:MAX(0, r - 0.8)].CGPath;
    _sheen.frame = CGRectMake(0, 0, bounds.size.width, MIN(bounds.size.height, 160));
    _sheen.cornerRadius = r;
    _sheen.cornerCurve = kCACornerCurveContinuous;
    [CATransaction commit];
}

@end


/* ==================== 应用格 ====================
 * 面板列表改成可切列数的网格：每行 1 个是原来的横排列表，2–5 个变成竖排
 * 小格（图标在上、名字在下、右上角小星）。格子自己按真实宽度排版，不再依赖
 * cell 创建时的估算宽度。
 */
@interface JBSAppTile : UIView
@property(nonatomic, readonly) JBSGlassPane *card;
@property(nonatomic, readonly) UIImageView *icon;
@property(nonatomic, readonly) UILabel *name;
@property(nonatomic, readonly) UIButton *star;
@property(nonatomic, copy) NSString *bid;
@property(nonatomic) NSInteger columns;
@property(nonatomic, copy) void (^onTap)(NSString *bid);
@property(nonatomic, copy) void (^onStar)(NSString *bid);
@property(nonatomic, copy) void (^onStarHold)(NSString *bid);
@end

@implementation JBSAppTile

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _card = [JBSGlassPane new];
        _card.userInteractionEnabled = NO;
        _card.layer.cornerCurve = kCACornerCurveContinuous;
        _card.layer.shadowColor = UIColor.blackColor.CGColor;
        _card.layer.shadowOpacity = 0.06;
        _card.layer.shadowRadius = 7;
        _card.layer.shadowOffset = CGSizeMake(0, 3);
        [self addSubview:_card];

        _icon = [UIImageView new];
        _icon.contentMode = UIViewContentModeScaleAspectFit;
        _icon.layer.cornerCurve = kCACornerCurveContinuous;
        _icon.clipsToBounds = YES;
        [self addSubview:_icon];

        _name = [UILabel new];
        _name.textColor = UIColor.labelColor;
        _name.textAlignment = NSTextAlignmentLeft;
        _name.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_name];

        _star = [UIButton buttonWithType:UIButtonTypeSystem];
        _star.layer.cornerCurve = kCACornerCurveContinuous;
        [_star addTarget:self action:@selector(tileStarTapped:) forControlEvents:UIControlEventTouchUpInside];
        UILongPressGestureRecognizer *hold =
            [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(tileStarHeld:)];
        hold.minimumPressDuration = 0.45;
        [_star addGestureRecognizer:hold];
        [self addSubview:_star];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tileTapped:)];
        [self addGestureRecognizer:tap];
    }
    return self;
}

- (void)tileTapped:(UITapGestureRecognizer *)g {
    (void)g;
    if (self.bid.length && self.onTap) self.onTap(self.bid);
}

- (void)tileStarTapped:(UIButton *)sender {
    (void)sender;
    if (self.bid.length && self.onStar) self.onStar(self.bid);
}

- (void)tileStarHeld:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    if (self.bid.length && self.onStarHold) self.onStarHold(self.bid);
}

- (void)setColumns:(NSInteger)columns {
    _columns = columns;
    CGFloat r = (columns <= 1) ? 16 : 14;
    _card.glassRadius = r;
    _card.layer.cornerRadius = r;
    _star.layer.cornerRadius = (columns <= 1) ? 17 : 10;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    if (w < 20 || h < 20) return;
    _card.frame = self.bounds;
    if (self.columns <= 1) {
        _name.textAlignment = NSTextAlignmentLeft;
        CGFloat iconSide = 30;
        _icon.layer.cornerRadius = 8;
        _icon.frame = CGRectMake(16, floor((h - iconSide) / 2), iconSide, iconSide);
        CGFloat starSide = 34;
        _star.frame = CGRectMake(w - 12 - starSide, floor((h - starSide) / 2), starSide, starSide);
        CGFloat textX = CGRectGetMaxX(_icon.frame) + 12;
        CGFloat textW = MAX(1, CGRectGetMinX(_star.frame) - 10 - textX);
        _name.frame = CGRectMake(textX, 0, textW, h);
    } else {
        _name.textAlignment = NSTextAlignmentCenter;
        CGFloat iconSide = (self.columns >= 4) ? 28 : (self.columns == 3 ? 32 : 38);
        CGFloat iconY = (self.columns >= 4) ? 19 : 15;
        _icon.layer.cornerRadius = MIN(9, iconSide * 0.24);
        _icon.frame = CGRectMake(floor((w - iconSide) / 2), iconY, iconSide, iconSide);
        CGFloat nameY = CGRectGetMaxY(_icon.frame) + 5;
        _name.frame = CGRectMake(3, nameY, MAX(1, w - 6), MAX(12, h - nameY - 5));
        CGFloat starSide = (self.columns >= 4) ? 18 : 20;
        _star.frame = CGRectMake(w - starSide - 4, 4, starSide, starSide);
    }
}

@end

@interface JBSAppRowCell : UITableViewCell
@property(nonatomic) NSInteger columns;
@property(nonatomic, copy) void (^onTap)(NSString *bid);
@property(nonatomic, copy) void (^onStar)(NSString *bid);
@property(nonatomic, copy) void (^onStarHold)(NSString *bid);
- (void)configureWithApps:(NSArray<NSDictionary *> *)apps;
@end

@implementation JBSAppRowCell {
    NSMutableArray<JBSAppTile *> *_tiles;
}

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        self.backgroundColor = UIColor.clearColor;
        self.contentView.backgroundColor = UIColor.clearColor;
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.textLabel.hidden = YES;
        self.imageView.hidden = YES;
        _tiles = [NSMutableArray array];
    }
    return self;
}

- (JBSAppTile *)tileAtIndex:(NSInteger)idx {
    while ((NSInteger)_tiles.count <= idx) {
        JBSAppTile *t = [JBSAppTile new];
        __weak typeof(self) weak = self;
        t.onTap = ^(NSString *bid) { typeof(self) s = weak; if (s && s.onTap) s.onTap(bid); };
        t.onStar = ^(NSString *bid) { typeof(self) s = weak; if (s && s.onStar) s.onStar(bid); };
        t.onStarHold = ^(NSString *bid) { typeof(self) s = weak; if (s && s.onStarHold) s.onStarHold(bid); };
        [_tiles addObject:t];
        [self.contentView addSubview:t];
    }
    return _tiles[(NSUInteger)idx];
}

- (void)setColumns:(NSInteger)columns {
    _columns = columns;
    for (JBSAppTile *t in _tiles) t.columns = columns;
    [self setNeedsLayout];
}

- (void)configureWithApps:(NSArray<NSDictionary *> *)apps {
    for (NSInteger i = 0; i < (NSInteger)apps.count; i++) {
        NSDictionary *app = apps[(NSUInteger)i];
        JBSAppTile *t = [self tileAtIndex:i];
        t.hidden = NO;
        t.bid = app[@"id"];
        t.columns = self.columns;
        BOOL chosen = [app[@"chosen"] boolValue];
        BOOL starred = [app[@"starred"] boolValue];
        NSString *label = app[@"name"] ?: @"";
        if ([app[@"risky"] boolValue]) label = [label stringByAppendingString:@" ⚠"];
        t.name.text = label;
        t.name.font = [UIFont systemFontOfSize:(self.columns <= 1 ? 15 : (self.columns >= 4 ? 11 : 12.5))
                                        weight:(chosen ? UIFontWeightSemibold : UIFontWeightRegular)];
        t.name.textColor = chosen ? UIColor.systemBlueColor : UIColor.labelColor;

        [t.card setGlassColors:chosen
            ? @[[UIColor.systemBlueColor colorWithAlphaComponent:0.24],
                [UIColor.systemBlueColor colorWithAlphaComponent:0.13]]
            : @[[UIColor colorWithWhite:0.995 alpha:1],
                [UIColor colorWithWhite:0.935 alpha:1],
                [UIColor colorWithWhite:0.90 alpha:1]]];
        t.card.layer.borderColor = chosen ? [UIColor.systemBlueColor colorWithAlphaComponent:0.5].CGColor
                                           : UIColor.clearColor.CGColor;
        t.card.layer.borderWidth = 1;

        t.icon.image = app[@"icon"];
        [t.star setImage:[UIImage systemImageNamed:(starred ? @"star.fill" : @"star")]
                 forState:UIControlStateNormal];
        t.star.tintColor = starred ? [UIColor colorWithRed:0.94 green:0.62 blue:0.06 alpha:1]
                                   : UIColor.tertiaryLabelColor;
        t.star.backgroundColor = starred ? [UIColor colorWithRed:1.0 green:0.80 blue:0.24 alpha:0.30]
                                         : [UIColor colorWithWhite:0.5 alpha:0.08];
        t.star.accessibilityIdentifier = app[@"id"];
    }
    for (NSInteger i = (NSInteger)apps.count; i < (NSInteger)_tiles.count; i++) _tiles[(NSUInteger)i].hidden = YES;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width;
    CGFloat h = self.contentView.bounds.size.height;
    if (w < 40 || h < 20) return;
    NSInteger cols = MAX(1, self.columns);
    NSUInteger shown = 0;
    for (JBSAppTile *t in _tiles) if (!t.hidden) shown++;
    if (!shown) return;
    if (cols == 1) {
        for (JBSAppTile *c in _tiles) if (!c.hidden) { c.frame = CGRectInset(CGRectMake(0, 0, w, h), 3, 3); break; }
        return;
    }
    CGFloat gap = 8, inset = 6;
    CGFloat tileW = (w - inset * 2 - gap * (cols - 1)) / cols;
    CGFloat tileH = h - 8;
    NSInteger i = 0;
    for (JBSAppTile *t in _tiles) {
        if (t.hidden) continue;
        t.frame = CGRectMake(inset + i * (tileW + gap), 4, tileW, tileH);
        i++;
    }
}

@end

@interface JBSSplitSheet () <UITableViewDataSource, UITableViewDelegate>
@property(nonatomic) UIView *dim;
@property(nonatomic) UIView *card;
@property(nonatomic) UILabel *titleLabel;
@property(nonatomic) UILabel *subtitleLabel;
@property(nonatomic) JBSTinyPill *closeButton;
@property(nonatomic) JBSTinyPill *killButton;
@property(nonatomic) JBSTinyPill *cancelButton;
@property(nonatomic) UIView *splitTile;
@property(nonatomic) UIView *floatTile;
@property(nonatomic) UIView *fullTile;
@property(nonatomic) JBSModeIcon *splitIcon;
@property(nonatomic) JBSModeIcon *floatIcon;
@property(nonatomic) JBSModeIcon *fullIcon;
@property(nonatomic) UILabel *splitTitle;
@property(nonatomic) UILabel *floatTitle;
@property(nonatomic) UILabel *fullTitle;
@property(nonatomic) UILabel *splitSub;
@property(nonatomic) UILabel *floatSub;
@property(nonatomic) UILabel *fullSub;
@property(nonatomic) UIButton *tabFavButton;
@property(nonatomic) UIButton *tabWorkButton;
@property(nonatomic) UIButton *tabLifeButton;
@property(nonatomic) UIButton *tabAllButton;
@property(nonatomic) UIView *tabLine;
@property(nonatomic) UIView *tabPill;        // 页签的玻璃胶囊底
@property(nonatomic) UIView *tabHighlight;   // 选中那块蓝色渐变滑块
@property(nonatomic) UITableView *table;
@property(nonatomic) NSInteger gridColumns;   // 每行几个应用：1 = 横排列表，2–5 = 网格
@property(nonatomic) UILabel *bottomHint;
@property(nonatomic) NSInteger tabIndex;   // 0 常用 / 1 工作 / 2 生活 / 3 全部
@property(nonatomic) NSMutableArray<NSDictionary *> *rows;
@property(nonatomic) NSMutableDictionary<NSString *, UIImage *> *iconCache;
@property(nonatomic) CGFloat cardHeight;
@property(nonatomic) NSInteger lastLaidTabIndex;
@property(nonatomic, copy) NSSet<NSString *> *riskySet;
@property(nonatomic) NSMutableArray<NSString *> *picked;   // 已点选的应用，最多两个
@property(nonatomic) NSMutableString *query;                  // 搜索关键字
@property(nonatomic) BOOL searching;
@property(nonatomic) UIView *searchBar;                       // 面板内搜索条
@property(nonatomic) UILabel *searchLabel;
@property(nonatomic) UIView *keyboard;                        // 自绘键盘（SB 里系统键盘弹不出来）
@end

@implementation JBSSplitSheet

+ (instancetype)showIn:(UIView *)host
              floating:(BOOL)floating
             favorites:(NSArray<NSString *> *)favorites
             installed:(NSArray<NSString *> *)installed
          pendingFirst:(NSString *)pendingFirst {
    JBSSplitSheet *sheet = [[JBSSplitSheet alloc] initWithFrame:host.bounds];
    sheet.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // 设置里的「默认模式」：新开面板（不是延续已存在的悬浮会话）时按它预选。
    NSInteger defMode = 0;
    if (!floating) {
        id saved = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("DefaultMode"),
                                                                   CFSTR("com.jiboteng.split"));
        if (saved) defMode = [saved integerValue];
    }
    sheet.floatingMode = (defMode == 1) ? YES : floating;
    sheet.fullScreenOnly = (defMode == 2);
    sheet.favorites = favorites ?: @[];
    sheet.installed = installed ?: @[];
    sheet.pendingFirst = pendingFirst;
    if (pendingFirst.length) [sheet.picked addObject:pendingFirst];
    sheet.tabIndex = 0;   // 默认落在「常用」
    sheet.lastLaidTabIndex = -1;
    [sheet buildUI];
    [sheet reloadRows];
    [host addSubview:sheet];
    [sheet setNeedsLayout];
    [sheet layoutIfNeeded];
    [sheet animateIn];
    if (sheet.startInSearch && !sheet.searching) [sheet searchTapped:nil];
    return sheet;
}

// 自绘键盘只能打字母，所以把中文名转成拼音一起匹配：打 gaode / gddt 都能搜到"高德地图"。
static NSString *JBSPinyinFor(NSString *text) {
    if (!text.length) return @"";
    NSMutableString *mutable = [text mutableCopy];
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformMandarinLatin, false);
    CFStringTransform((__bridge CFMutableStringRef)mutable, NULL, kCFStringTransformStripDiacritics, false);
    return [mutable lowercaseString];
}

static NSString *JBSInitialsFor(NSString *pinyin) {
    NSMutableString *initials = [NSMutableString string];
    for (NSString *word in [pinyin componentsSeparatedByString:@" "])
        if (word.length) [initials appendString:[word substringToIndex:1]];
    return initials;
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
    // 面板自己锁定浅色：卡片是半透明白，深色模式下深字会看不见。
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleLight;

    self.dim = [[UIView alloc] initWithFrame:self.bounds];
    self.dim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.dim.backgroundColor = [UIColor colorWithWhite:0 alpha:0.30];
    [self addSubview:self.dim];
    [self.dim addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(closeTapped:)]];

    // 液态玻璃主面板：乳白渐变 + 顶面高光 + 折射亮边，浮在桌面上。
    JBSGlassPane *cardPane = [JBSGlassPane new];
    cardPane.glassRadius = 28;
    cardPane.topSheen = YES;
    cardPane.deepGlass = YES;
    [cardPane setGlassColors:@[[UIColor colorWithRed:0.995 green:1.0 blue:1.0 alpha:1],
                               [UIColor colorWithRed:0.945 green:0.955 blue:0.985 alpha:1],
                               [UIColor colorWithRed:0.90 green:0.915 blue:0.955 alpha:1]]];
    cardPane.layer.cornerRadius = 28;
    cardPane.layer.cornerCurve = kCACornerCurveContinuous;
    cardPane.layer.shadowColor = UIColor.blackColor.CGColor;
    cardPane.layer.shadowOpacity = 0.24;
    cardPane.layer.shadowRadius = 34;
    cardPane.layer.shadowOffset = CGSizeMake(0, 18);
    self.card = cardPane;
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

    self.closeButton = [JBSTinyPill pillWithSymbol:@"xmark" title:@"关闭"
                                             color:UIColor.secondaryLabelColor];
    [self.closeButton addTarget:self action:@selector(closeTapped:)];
    [self.card addSubview:self.closeButton];
    // 结束进程：把拉起的应用一并收掉，桌面回到干净状态。
    self.killButton = [JBSTinyPill pillWithSymbol:@"power" title:@"结束" color:UIColor.systemRedColor];
    [self.killButton addTarget:self action:@selector(killTapped:)];
    [self.card addSubview:self.killButton];
    // 搜索应用：面板里就地筛选，不用翻长列表。
    self.cancelButton = [JBSTinyPill pillWithSymbol:@"magnifyingglass" title:@"搜索"
                                               color:UIColor.systemBlueColor];
    [self.cancelButton addTarget:self action:@selector(searchTapped:)];
    [self.card addSubview:self.cancelButton];

    self.searchBar = [UIView new];
    self.searchBar.backgroundColor = UIColor.secondarySystemBackgroundColor;
    self.searchBar.layer.cornerRadius = 10;
    self.searchBar.hidden = YES;
    [self.card addSubview:self.searchBar];
    self.searchLabel = [self label:@"搜索应用" size:13.5 weight:UIFontWeightRegular
                             color:UIColor.tertiaryLabelColor];
    [self.searchBar addSubview:self.searchLabel];
    UIButton *clear = [UIButton buttonWithType:UIButtonTypeSystem];
    clear.tag = 601;
    [clear setImage:[UIImage systemImageNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    clear.tintColor = UIColor.tertiaryLabelColor;
    [clear addTarget:self action:@selector(clearQuery) forControlEvents:UIControlEventTouchUpInside];
    [self.searchBar addSubview:clear];

    self.keyboard = [self buildKeyboard];
    self.keyboard.hidden = YES;
    [self.card addSubview:self.keyboard];

    self.splitTile = [self tileWithStyle:0 action:@selector(splitTileTapped:)];
    self.floatTile = [self tileWithStyle:1 action:@selector(floatTileTapped:)];
    self.fullTile = [self tileWithStyle:2 action:@selector(fullTileTapped:)];
    [self.card addSubview:self.splitTile];
    [self.card addSubview:self.floatTile];
    [self.card addSubview:self.fullTile];

    JBSGlassPane *tabPane = [JBSGlassPane new];
    tabPane.glassRadius = 17;
    tabPane.deepGlass = YES;
    [tabPane setGlassColors:@[[UIColor colorWithRed:0.955 green:0.965 blue:0.99 alpha:1],
                              [UIColor colorWithRed:0.885 green:0.90 blue:0.935 alpha:1]]];
    tabPane.layer.cornerRadius = 17;
    tabPane.layer.cornerCurve = kCACornerCurveContinuous;
    self.tabPill = tabPane;
    [self.card addSubview:self.tabPill];

    // 选中滑块：蓝色渐变 + 一圈蓝光晕。
    self.tabHighlight = [UIView new];
    self.tabHighlight.layer.cornerRadius = 15;
    self.tabHighlight.layer.cornerCurve = kCACornerCurveContinuous;
    self.tabHighlight.layer.shadowColor = UIColor.systemBlueColor.CGColor;
    self.tabHighlight.layer.shadowOpacity = 0.35;
    self.tabHighlight.layer.shadowRadius = 8;
    self.tabHighlight.layer.shadowOffset = CGSizeZero;
    CAGradientLayer *tabGradient = [CAGradientLayer layer];
    tabGradient.colors = @[(id)[UIColor colorWithRed:0.19 green:0.47 blue:1.0 alpha:1].CGColor,
                           (id)[UIColor colorWithRed:0.38 green:0.74 blue:1.0 alpha:1].CGColor];
    tabGradient.startPoint = CGPointMake(0, 0);
    tabGradient.endPoint = CGPointMake(1, 1);
    tabGradient.cornerRadius = 15;
    [self.tabHighlight.layer insertSublayer:tabGradient atIndex:0];
    [self.tabPill addSubview:self.tabHighlight];

    self.tabFavButton = [self tabButton:JBSStarGroups()[0] index:0];
    self.tabWorkButton = [self tabButton:JBSStarGroups()[1] index:1];
    self.tabLifeButton = [self tabButton:JBSStarGroups()[2] index:2];
    self.tabAllButton = [self tabButton:@"全部" index:3];
    [self.tabPill addSubview:self.tabFavButton];
    [self.tabPill addSubview:self.tabWorkButton];
    [self.tabPill addSubview:self.tabLifeButton];
    [self.tabPill addSubview:self.tabAllButton];

    self.tabLine = [UIView new];
    self.tabLine.backgroundColor = UIColor.systemBlueColor;
    self.tabLine.layer.cornerRadius = 1.5;
    self.tabLine.hidden = YES;   // 有了滑块，下划线不用了
    [self.card addSubview:self.tabLine];

    self.table = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    self.table.backgroundColor = UIColor.clearColor;
    self.table.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.table.rowHeight = 70;
    self.table.backgroundColor = UIColor.clearColor;
    self.table.showsVerticalScrollIndicator = YES;
    self.table.dataSource = self;
    self.table.delegate = self;
    self.table.contentInset = UIEdgeInsetsMake(0, 0, 4, 0);
    self.table.allowsSelection = NO;   // 格子自己接手势，别和表格选中重复触发
    NSInteger defaultCols = 1;
    id savedCols = (__bridge_transfer id)CFPreferencesCopyAppValue(CFSTR("GridColumns"),
                                                                   CFSTR("com.jiboteng.split"));
    if (savedCols) defaultCols = [savedCols integerValue];
    self.gridColumns = MAX(1, MIN(5, defaultCols));
    [self.card addSubview:self.table];

    self.bottomHint = [self label:@"点应用直接开始 · 点空白处收起" size:11 weight:UIFontWeightRegular
                            color:UIColor.tertiaryLabelColor];
    self.bottomHint.textAlignment = NSTextAlignmentCenter;
    [self.card addSubview:self.bottomHint];

    self.iconCache = [NSMutableDictionary dictionary];
    [self refreshSelection];
}

// 自绘键盘：SpringBoard 注入窗口里系统键盘弹不出来，只能自己画一套点着用。
- (UIView *)buildKeyboard {
    UIView *kb = [UIView new];
    kb.backgroundColor = UIColor.clearColor;
    NSArray<NSString *> *rows = @[@"qwertyuiop", @"asdfghjkl", @"zxcvbnm"];
    for (NSUInteger r = 0; r < rows.count; r++) {
        NSString *letters = rows[r];
        for (NSUInteger c = 0; c < letters.length; c++) {
            NSString *ch = [letters substringWithRange:NSMakeRange(c, 1)];
            UIButton *key = [self keyButton:ch tag:700];
            key.tag = 700 + (NSInteger)r;
            [key addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
            [key setTitle:ch forState:UIControlStateNormal];
            [kb addSubview:key];
        }
    }
    NSArray<NSString *> *funcs = @[@"⌫", @"空格", @"清空", @"完成"];
    for (NSUInteger i = 0; i < funcs.count; i++) {
        UIButton *key = [self keyButton:funcs[i] tag:800];
        key.tag = 800 + (NSInteger)i;
        [key addTarget:self action:@selector(keyTapped:) forControlEvents:UIControlEventTouchUpInside];
        if ([funcs[i] isEqualToString:@"完成"]) {
            key.backgroundColor = UIColor.systemBlueColor;
            [key setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        }
        [kb addSubview:key];
    }
    return kb;
}

- (UIButton *)keyButton:(NSString *)title tag:(NSInteger)tag {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    (void)tag;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.labelColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
    b.backgroundColor = UIColor.tertiarySystemFillColor;
    b.layer.cornerRadius = 6;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    return b;
}

- (void)beginSearch {
    if (!self.searching) [self searchTapped:nil];
}

- (void)searchTapped:(id)sender {
    (void)sender;
    self.searching = !self.searching;
    if (self.searching) {
        self.query = [NSMutableString string];
        self.searchBar.hidden = NO;
        self.keyboard.hidden = NO;
        [self reloadRows];
    } else {
        self.searchBar.hidden = YES;
        self.keyboard.hidden = YES;
        self.query = [NSMutableString string];
        [self reloadRows];
    }
    [self updateSearchButton];
    [self setNeedsLayout];
    [self layoutIfNeeded];
    [self updateSearchLabel];
}

- (void)updateSearchButton {
    BOOL on = self.searching;
    [self.cancelButton setSymbol:(on ? @"chevron.up" : @"magnifyingglass")
                           title:(on ? @"收起" : @"搜索")];
}

- (void)updateSearchLabel {
    if (!self.searchLabel) return;
    BOOL empty = (self.query.length == 0);
    self.searchLabel.text = empty ? @"搜索应用" : self.query;
    self.searchLabel.textColor = empty ? UIColor.tertiaryLabelColor : UIColor.labelColor;
}

- (void)clearQuery {
    self.query = [NSMutableString string];
    [self updateSearchLabel];
    [self reloadRows];
}

- (void)keyTapped:(UIButton *)sender {
    NSString *t = [sender titleForState:UIControlStateNormal];
    if (!t.length) return;
    if ([t isEqualToString:@"完成"]) { [self searchTapped:nil]; return; }
    if ([t isEqualToString:@"清空"]) { [self clearQuery]; return; }
    if ([t isEqualToString:@"⌫"]) {
        if (self.query.length) {
            [self.query deleteCharactersInRange:NSMakeRange(self.query.length - 1, 1)];
            [self updateSearchLabel];
            [self reloadRows];
        }
        return;
    }
    if ([t isEqualToString:@"空格"]) [self.query appendString:@" "];
    else [self.query appendString:t];
    [self updateSearchLabel];
    [self reloadRows];
}

- (UIButton *)tabButton:(NSString *)title index:(NSInteger)index {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.tag = 400 + index;
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold];
    [b addTarget:self action:@selector(tabTapped:) forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (UIView *)tileWithStyle:(NSInteger)style action:(SEL)action {
    JBSGlassPane *tile = [JBSGlassPane new];
    tile.glassRadius = 22;
    tile.topSheen = YES;
    tile.deepGlass = YES;
    [tile setGlassColors:@[[UIColor colorWithRed:1.0 green:1.0 blue:1.0 alpha:1],
                           [UIColor colorWithRed:0.93 green:0.94 blue:0.97 alpha:1],
                           [UIColor colorWithRed:0.885 green:0.90 blue:0.94 alpha:1]]];
    tile.layer.cornerRadius = 22;
    tile.layer.cornerCurve = kCACornerCurveContinuous;
    tile.layer.borderWidth = 1;
    tile.layer.borderColor = [UIColor colorWithWhite:0 alpha:0.05].CGColor;
    tile.layer.shadowColor = UIColor.blackColor.CGColor;
    tile.layer.shadowOpacity = 0.08;
    tile.layer.shadowRadius = 10;
    tile.layer.shadowOffset = CGSizeMake(0, 4);
    [tile addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:action]];

    JBSModeIcon *icon = [[JBSModeIcon alloc] initWithFrame:CGRectMake(0, 0, 34, 34)];
    icon.backgroundColor = UIColor.clearColor;
    icon.opaque = NO;
    icon.style = style;
    icon.tag = 201;
    [tile addSubview:icon];

    NSArray<NSString *> *titles = @[@"上下分屏", @"悬浮小窗", @"全屏打开"];
    NSArray<NSString *> *subs = @[@"两边对照", @"随手打开", @"整个屏幕"];
    UILabel *title = [self label:titles[(NSUInteger)style] size:13.5 weight:UIFontWeightSemibold
                           color:UIColor.labelColor];
    title.textAlignment = NSTextAlignmentCenter;
    title.tag = 202;
    [tile addSubview:title];

    UILabel *sub = [self label:subs[(NSUInteger)style]
                          size:10 weight:UIFontWeightRegular color:UIColor.secondaryLabelColor];
    sub.textAlignment = NSTextAlignmentCenter;
    sub.tag = 203;
    [tile addSubview:sub];

    if (style == 1) {
        self.floatIcon = icon; self.floatTitle = title; self.floatSub = sub;
    } else if (style == 2) {
        self.fullIcon = icon; self.fullTitle = title; self.fullSub = sub;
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

    CGFloat btnH = 26, btnW = 54, gap = 6;
    CGFloat right = cardW - 18 - btnW;
    self.titleLabel.frame = CGRectMake(20, 18, right - 20 - 8, 30);
    self.subtitleLabel.frame = CGRectMake(20, 50, right - 20 - 8, 17);
    self.closeButton.frame = CGRectMake(right, 18, btnW, btnH);
    self.killButton.frame = CGRectMake(right - (btnW + gap), 18, btnW, btnH);
    self.cancelButton.frame = CGRectMake(right - 2 * (btnW + gap), 18, btnW, btnH);

    CGFloat tileGap = 8;
    CGFloat tileW = (cardW - 32 - 2 * tileGap) / 3;
    self.splitTile.frame = CGRectMake(16, 80, tileW, 114);
    self.floatTile.frame = CGRectMake(16 + tileW + tileGap, 80, tileW, 114);
    self.fullTile.frame = CGRectMake(16 + 2 * (tileW + tileGap), 80, tileW, 114);

    for (UIView *tile in @[self.splitTile, self.floatTile, self.fullTile]) {
        CGFloat tw = tile.bounds.size.width;
        [[tile viewWithTag:201] setFrame:CGRectMake((tw - 34) / 2, 14, 34, 34)];
        [[tile viewWithTag:202] setFrame:CGRectMake(0, 58, tw, 18)];
        [[tile viewWithTag:203] setFrame:CGRectMake(0, 80, tw, 15)];
    }

    CGFloat tabY = 206;
    if (self.searching) {
        self.splitTile.hidden = YES; self.floatTile.hidden = YES; self.fullTile.hidden = YES;
        self.searchBar.frame = CGRectMake(16, 78, cardW - 32, 38);
        self.searchLabel.frame = CGRectMake(12, 0, cardW - 32 - 44, 38);
        [[self.searchBar viewWithTag:601] setFrame:CGRectMake(cardW - 32 - 34, 9, 20, 20)];
        tabY = 126;
        CGFloat kbH = 214;
        self.keyboard.frame = CGRectMake(0, cardH - kbH, cardW, kbH);
        CGFloat kbW = cardW - 16;
        NSArray<NSString *> *rows = @[@"qwertyuiop", @"asdfghjkl", @"zxcvbnm"];
        CGFloat keyGap = 4, keyH = 40;
        for (NSInteger r = 0; r < 3; r++) {
            NSString *letters = rows[(NSUInteger)r];
            CGFloat kw = (kbW - (letters.length - 1) * keyGap) / letters.length;
            CGFloat x0 = (cardW - (kw * letters.length + keyGap * (letters.length - 1))) / 2;
            NSInteger idx = 0;
            for (UIView *v in self.keyboard.subviews) {
                if (![v isKindOfClass:UIButton.class]) continue;
                if (v.tag < 700 || v.tag > 702) continue;
                if (v.tag - 700 != r) continue;
                v.frame = CGRectMake(x0 + idx * (kw + keyGap), 8 + r * (keyH + 6), kw, keyH);
                idx++;
            }
        }
        CGFloat fy = 8 + 3 * (keyH + 6);
        UIButton *fnDel = (UIButton *)[self.keyboard viewWithTag:800];
        UIButton *fnSpace = (UIButton *)[self.keyboard viewWithTag:801];
        UIButton *fnClear = (UIButton *)[self.keyboard viewWithTag:802];
        UIButton *fnDone = (UIButton *)[self.keyboard viewWithTag:803];
        CGFloat delW = 58, clearW = 58, doneW = 70;
        CGFloat spaceW = cardW - 16 - delW - clearW - doneW - keyGap * 3;
        fnDel.frame = CGRectMake(8, fy, delW, keyH);
        fnSpace.frame = CGRectMake(8 + delW + keyGap, fy, spaceW, keyH);
        fnClear.frame = CGRectMake(8 + delW + spaceW + keyGap * 2, fy, clearW, keyH);
        fnDone.frame = CGRectMake(8 + delW + spaceW + clearW + keyGap * 3, fy, doneW, keyH);
        self.table.frame = CGRectMake(0, tabY + 40, cardW, MAX(80, cardH - (tabY + 40) - kbH - 6));
        self.bottomHint.hidden = YES;
    } else {
        self.splitTile.hidden = NO; self.floatTile.hidden = NO; self.fullTile.hidden = NO;
        self.searchBar.hidden = YES;
        self.keyboard.hidden = YES;
        self.bottomHint.hidden = NO;
        self.table.frame = CGRectMake(0, 246, cardW, cardH - 246 - 30);
    }
    CGFloat pillW = cardW - 32;
    self.tabPill.frame = CGRectMake(16, tabY, pillW, 34);
    CGFloat tabW = pillW / 4;
    NSArray<UIButton *> *tabs = @[self.tabFavButton, self.tabWorkButton, self.tabLifeButton, self.tabAllButton];
    for (NSInteger i = 0; i < (NSInteger)tabs.count; i++)
        tabs[(NSUInteger)i].frame = CGRectMake(i * tabW, 0, tabW, 34);
    NSInteger sel = MAX(0, MIN(3, self.tabIndex));
    self.tabHighlight.frame = CGRectMake(sel * tabW + 2, 2, MAX(1, tabW - 4), 30);
    for (CALayer *layer in self.tabHighlight.layer.sublayers)
        if ([layer isKindOfClass:CAGradientLayer.class]) layer.frame = self.tabHighlight.bounds;
    self.tabLine.frame = CGRectZero;

    if (!self.searching) self.table.frame = CGRectMake(0, 246, cardW, cardH - 246 - 30);
    self.bottomHint.frame = CGRectMake(0, cardH - 24, cardW, 15);
    self.dim.frame = self.bounds;
    [self syncGridMetrics];
    self.lastLaidTabIndex = self.tabIndex;
}

#pragma mark - 数据

- (NSMutableArray<NSString *> *)picked {
    if (!_picked) _picked = [NSMutableArray array];
    return _picked;
}

- (void)reloadRows {
    NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    NSArray<NSString *> *ids = (self.tabIndex < 3) ? JBSStarredAppsInGroup(self.tabIndex) : self.installed;
    NSSet<NSString *> *known = [NSSet setWithArray:self.installed];
    for (NSString *bid in ids) {
        if (![bid isKindOfClass:NSString.class] || !bid.length) continue;
        if (![known containsObject:bid]) continue;      // 已卸载的收藏不显示
        NSString *name = JBSAppDisplayName(bid);
        if (!name.length || [name isEqualToString:bid]) continue;
        if (self.query.length) {
            NSString *q = [self.query lowercaseString];
            NSString *hay = [name lowercaseString];
            NSString *pinyin = JBSPinyinFor(name);
            BOOL hit = ([hay rangeOfString:q].location != NSNotFound)
                    || ([pinyin rangeOfString:q].location != NSNotFound)
                    || ([JBSInitialsFor(pinyin) rangeOfString:q].location != NSNotFound);
            if (!hit) continue;
        }
        [rows addObject:@{@"id":bid, @"name":name}];
    }
    self.rows = rows;
    self.riskySet = [NSSet setWithArray:JBSRiskyApps()];

    UILabel *empty = nil;
    if (!rows.count) {
        NSString *hint = @"没有读到已安装应用";
        if (self.tabIndex < 3) {
            hint = [NSString stringWithFormat:@"「%@」还没有应用\n在全部里点右侧 ★ 收进来，长按 ★ 可以换分类",
                    JBSStarGroups()[MAX(0, MIN(2, self.tabIndex))]];
        }
        empty = [self label:hint
                      size:13 weight:UIFontWeightRegular color:UIColor.tertiaryLabelColor];
        empty.numberOfLines = 0;
        empty.textAlignment = NSTextAlignmentCenter;
        empty.frame = CGRectMake(0, 0, 240, 80);
    }
    self.table.backgroundView = empty;
    [self.table reloadData];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    NSInteger cols = MAX(1, self.gridColumns);
    return (NSInteger)((self.rows.count + (NSUInteger)cols - 1) / (NSUInteger)cols);
}

- (CGFloat)rowHeightForColumns:(NSInteger)cols width:(CGFloat)w {
    if (cols <= 1) return 70;
    CGFloat tileH = (cols == 2) ? 92 : (cols == 3 ? 86 : 78);
    return tileH + 8;
}

- (void)syncGridMetrics {
    CGFloat w = self.table.bounds.size.width;
    if (w < 60) return;
    CGFloat h = [self rowHeightForColumns:MAX(1, self.gridColumns) width:w];
    if (fabs(self.table.rowHeight - h) < 0.5) return;
    self.table.rowHeight = h;
    [self.table reloadData];
}

- (void)reloadVisibleRows {
    [self.table reloadData];
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    static NSString *reuse = @"jbs-sheet-app";
    JBSAppRowCell *cell = (JBSAppRowCell *)[tv dequeueReusableCellWithIdentifier:reuse];
    if (!cell) {
        cell = [[JBSAppRowCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuse];
        __weak typeof(self) weak = self;
        cell.onTap = ^(NSString *bid) { typeof(self) s = weak; if (s) [s handleAppTap:bid]; };
        cell.onStar = ^(NSString *bid) { typeof(self) s = weak; if (s) [s toggleStarForBundle:bid]; };
        cell.onStarHold = ^(NSString *bid) { typeof(self) s = weak; if (s) [s showGroupMenuForBundle:bid]; };
    }
    NSInteger cols = MAX(1, self.gridColumns);
    cell.columns = cols;
    NSInteger loc = ip.row * cols;
    NSInteger len = MIN(cols, (NSInteger)self.rows.count - loc);
    if (len <= 0) { [cell configureWithApps:@[]]; return cell; }
    NSMutableArray<NSDictionary *> *apps = [NSMutableArray array];
    for (NSInteger i = 0; i < len; i++) {
        NSDictionary *app = self.rows[(NSUInteger)(loc + i)];
        NSString *bid = app[@"id"];
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        d[@"id"] = bid ?: @"";
        d[@"name"] = app[@"name"] ?: @"";
        d[@"chosen"] = @([self.picked containsObject:bid]);
        d[@"risky"] = @([self.riskySet containsObject:bid]);
        d[@"starred"] = @(JBSIsStarred(bid));
        UIImage *icon = self.iconCache[bid];
        if (!icon) {
            icon = JBSAppIconImage(bid) ?: JBSLetterIconImage(app[@"name"]);
            if (icon) self.iconCache[bid] = icon;
        }
        if (icon && (icon.size.width > 40 || icon.size.height > 40)) {
            UIGraphicsBeginImageContextWithOptions(CGSizeMake(40, 40), NO, 0);
            [icon drawInRect:CGRectMake(0, 0, 40, 40)];
            UIImage *scaled = UIGraphicsGetImageFromCurrentImageContext();
            UIGraphicsEndImageContext();
            if (scaled) icon = scaled;
        }
        if (icon) d[@"icon"] = icon;
        [apps addObject:d];
    }
    [cell configureWithApps:apps];
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    // 应用格自己接手势；表格选中关掉后这里只是兜底。
    [tv deselectRowAtIndexPath:ip animated:YES];
}

- (void)handleAppTap:(NSString *)bid {
    if (!bid.length) return;
    if (self.fullScreenOnly) {
        // 全屏打开：选中即让系统把这个应用整屏拉起来。
        if (self.onPickFullScreen) self.onPickFullScreen(bid);
        [self dismiss];
        return;
    }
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
        [self reloadVisibleRows];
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
    [self reloadVisibleRows];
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

- (void)toggleStarForBundle:(NSString *)bid {
    if (!bid.length) return;
    BOOL wasStarred = JBSIsStarred(bid);
    JBSToggleStar(bid);
    // 新收进来的默认落在「常用」，之后可以长按 ★ 换分类。
    if (!wasStarred) JBSSetStarGroup(bid, 0);
    self.favorites = JBSStarredApps();
    if (self.tabIndex < 3 && wasStarred) {
        // 在收藏页取消收藏：把这一条去掉再整体重排，网格列数变了也对得上。
        NSMutableArray<NSDictionary *> *kept = [NSMutableArray array];
        for (NSDictionary *r in self.rows)
            if (![r[@"id"] isEqualToString:bid]) [kept addObject:r];
        self.rows = kept;
        if (!self.rows.count) { [self reloadRows]; return; }
        [self.table reloadData];
        return;
    }
    [self reloadVisibleRows];
}

- (void)showGroupMenuForBundle:(NSString *)bid {
    if (!bid.length) return;
    NSInteger current = JBSStarGroupOf(bid);
    __weak typeof(self) weak = self;
    NSArray<NSString *> *names = JBSStarGroups();
    NSMutableArray<NSDictionary *> *actions = [NSMutableArray array];
    for (NSInteger i = 0; i < (NSInteger)names.count; i++) {
        BOOL on = (i == current);
        NSString *title = on ? [names[(NSUInteger)i] stringByAppendingString:@"（当前）"]
                             : names[(NSUInteger)i];
        NSInteger target = i;
        [actions addObject:@{@"title": title, @"handler": ^{
            typeof(self) s = weak; if (!s) return;
            JBSSetStarGroup(bid, target);
            [s reloadRows];
        }}];
    }
    [actions addObject:@{@"title": @"取消", @"cancel": @YES}];
    [JBSNotice showIn:self
                title:@"放到哪一类"
              message:(JBSAppDisplayName(bid) ?: bid)
              actions:actions];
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

- (NSInteger)currentMode {
    if (self.fullScreenOnly) return 2;
    return self.floatingMode ? 1 : 0;
}

- (void)refreshSelection {
    UIColor *accent = UIColor.systemBlueColor;
    NSInteger mode = [self currentMode];
    NSArray<UIView *> *tiles = @[self.splitTile, self.floatTile, self.fullTile];
    NSArray<JBSModeIcon *> *icons = @[self.splitIcon, self.floatIcon, self.fullIcon];
    NSArray<UILabel *> *titles = @[self.splitTitle, self.floatTitle, self.fullTitle];
    for (NSInteger i = 0; i < 3; i++) {
        BOOL selected = (i == mode);
        UIView *tile = tiles[(NSUInteger)i];
        if ([tile isKindOfClass:JBSGlassPane.class]) {
            [(JBSGlassPane *)tile setGlassColors:selected
                ? @[[UIColor.systemBlueColor colorWithAlphaComponent:0.22],
                    [UIColor.systemBlueColor colorWithAlphaComponent:0.12]]
                : @[[UIColor colorWithRed:1.0 green:1.0 blue:1.0 alpha:1],
                    [UIColor colorWithRed:0.93 green:0.94 blue:0.97 alpha:1],
                    [UIColor colorWithRed:0.885 green:0.90 blue:0.94 alpha:1]]];
        }
        tile.layer.borderColor = selected ? accent.CGColor : [UIColor colorWithWhite:0 alpha:0.05].CGColor;
        tile.layer.borderWidth = selected ? 1.8 : 1;
        tile.layer.shadowColor = (selected ? accent : UIColor.blackColor).CGColor;
        tile.layer.shadowOpacity = selected ? 0.32 : 0.07;
        tile.layer.shadowRadius = selected ? 12 : 10;
        tile.layer.shadowOffset = selected ? CGSizeZero : CGSizeMake(0, 4);
        icons[(NSUInteger)i].tint = selected ? accent : UIColor.labelColor;
        titles[(NSUInteger)i].textColor = selected ? accent : UIColor.labelColor;
        [icons[(NSUInteger)i] setNeedsDisplay];
    }

    NSArray<UIButton *> *tabs = @[self.tabFavButton, self.tabWorkButton, self.tabLifeButton, self.tabAllButton];
    for (NSInteger i = 0; i < (NSInteger)tabs.count; i++) {
        BOOL on = (i == self.tabIndex);
        UIButton *b = tabs[(NSUInteger)i];
        b.titleLabel.font = [UIFont systemFontOfSize:14 weight:(on ? UIFontWeightSemibold : UIFontWeightMedium)];
        [b setTitleColor:(on ? UIColor.whiteColor : UIColor.secondaryLabelColor) forState:UIControlStateNormal];
    }
    // 滑块滑过去，不是跳过去。
    NSInteger sel = MAX(0, MIN(3, self.tabIndex));
    CGFloat pillW = MAX(1, self.tabPill.bounds.size.width);
    CGFloat tabW = pillW / 4;
    CGRect target = CGRectMake(sel * tabW + 2, 2, MAX(1, tabW - 4), 30);
    if (pillW < 40) {
        self.tabHighlight.frame = target;   // 还没布局，直接给位置，别播动画
    } else if (!CGRectEqualToRect(self.tabHighlight.frame, target)) {
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self.tabHighlight.frame = target;
        } completion:nil];
    }

    if (self.picked.count >= 2) {
        self.subtitleLabel.text = @"已选两个应用，正在分屏…";
    } else if (self.picked.count == 1) {
        self.subtitleLabel.text = [NSString stringWithFormat:@"已选 1/2：%@，再点一个应用",
                                   JBSAppDisplayName(self.picked.firstObject)];
    } else if (mode == 2) {
        self.subtitleLabel.text = @"选一个应用，直接全屏打开";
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

- (void)applyMode:(NSInteger)mode {
    if (mode == [self currentMode]) return;
    self.fullScreenOnly = (mode == 2);
    self.floatingMode = (mode == 1);
    if (mode == 2) {
        // 全屏打开只要一个应用，先把手上的选点清掉。
        [self.picked removeAllObjects];
        self.pendingFirst = nil;
        if (self.onPendingFirst) self.onPendingFirst(nil);
    }
    [self refreshSelection];
    [self reloadRows];
    if (self.onModeChange) self.onModeChange(self.floatingMode);
}

- (void)splitTileTapped:(UITapGestureRecognizer *)g { (void)g; [self applyMode:0]; }
- (void)floatTileTapped:(UITapGestureRecognizer *)g { (void)g; [self applyMode:1]; }
- (void)fullTileTapped:(UITapGestureRecognizer *)g { (void)g; [self applyMode:2]; }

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
    [UIView animateWithDuration:0.14 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
        self.card.transform = CGAffineTransformConcat(CGAffineTransformMakeTranslation(0, 60),
                                                      CGAffineTransformMakeScale(0.99, 0.99));
        self.card.alpha = 0;
        self.dim.alpha = 0;
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

- (void)animateIn {
    // 克制版入场：背景压暗，卡片从下方滑上来。
    // 上一版试过 3D 后仰 + 子视图错峰，和布局互相打架（按钮被撑大、卡片错位），已撤掉。
    self.dim.alpha = 0;
    self.card.transform = CGAffineTransformConcat(CGAffineTransformMakeTranslation(0, 60),
                                                  CGAffineTransformMakeScale(0.99, 0.99));
    self.card.alpha = 0;
    [UIView animateWithDuration:0.12 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.dim.alpha = 1;
    } completion:nil];
    [UIView animateWithDuration:0.19 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.card.transform = CGAffineTransformIdentity;
        self.card.alpha = 1;
    } completion:nil];
}

@end
