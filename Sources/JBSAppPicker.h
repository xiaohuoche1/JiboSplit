#ifndef JBS_APP_PICKER_H
#define JBS_APP_PICKER_H

#import <UIKit/UIKit.h>

@class JBSAppPicker;

/* SpringBoard 进程没有键盘焦点（文本框弹不出键盘），也没有可靠的 modal 环境
 * （present/dismiss 会把桌面带崩）。所以这个选择器是普通 UIView：
 * addSubview 显示、removeFromSuperview 关闭，全程不碰 key window。 */
@interface JBSAppPicker : UIView
/* singlePick=YES 时只选一个应用，onPick 的 second 传 nil（悬浮小窗就是单应用）。 */
@property(nonatomic) BOOL singlePick;
@property(nonatomic, copy) void (^onPick)(NSString *first, NSString *second);
@property(nonatomic, copy) void (^onCancel)(void);
- (void)showIn:(UIView *)host;
- (void)hide;
@end

#endif
