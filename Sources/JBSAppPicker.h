#ifndef JBS_APP_PICKER_H
#define JBS_APP_PICKER_H

#import <UIKit/UIKit.h>

/* SpringBoard 进程没有键盘焦点：UIAlertController 的文本框点得进去、键盘不弹，
 * 所以 Bundle ID 不让用户手打，直接列出已安装应用让用户点两次。
 * 同一个应用不能选两次（不支持双开）。 */
@interface JBSAppPicker : UIViewController
@property(nonatomic, copy) void (^onPick)(NSString *first, NSString *second);
@property(nonatomic, copy) void (^onCancel)(void);
@end

#endif
