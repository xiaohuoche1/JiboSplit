#ifndef JBS_NOTICE_H
#define JBS_NOTICE_H

#import <UIKit/UIKit.h>
#import <objc/runtime.h>

typedef void (^JBSAction)(void);
static const void *JBSNoticeHandlerKey=&JBSNoticeHandlerKey;

/* 非 modal 的提示面板：直接作为子视图塞进窗口，退出只做 removeFromSuperview。
 * actions 里每项：title / handler / 可选 destructive、cancel。 */
@interface JBSNotice : UIView
+ (void)showIn:(UIView *)host
         title:(NSString *)title
       message:(NSString *)message
       actions:(NSArray<NSDictionary *> *)actions;
@end

#endif
