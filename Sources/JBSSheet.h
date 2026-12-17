#ifndef JBS_SHEET_H
#define JBS_SHEET_H

#import <UIKit/UIKit.h>

/* 呼出面板：底部卡片式（不是 modal，也不碰 key window）。
 * 上面是模式选择（上下分屏 / 悬浮小窗），下面是最近用过的应用。 */
@interface JBSSplitSheet : UIView
@property(nonatomic) BOOL floatingMode;
@property(nonatomic, copy) NSArray<NSString *> *recentApps;
@property(nonatomic, copy) void (^onModeChange)(BOOL floating);
@property(nonatomic, copy) void (^onPickApp)(NSString *bundleID, BOOL floating);
@property(nonatomic, copy) void (^onClose)(void);
+ (instancetype)showIn:(UIView *)host
              floating:(BOOL)floating
                recent:(NSArray<NSString *> *)recent;
- (void)dismiss;
@end

#endif
