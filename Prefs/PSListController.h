#ifndef JBS_PRIVATE_PSLISTCONTROLLER_H
#define JBS_PRIVATE_PSLISTCONTROLLER_H
#import <UIKit/UIKit.h>

// Compile-time declaration only: PSListController belongs to the system
// Preferences framework and is resolved by dyld at load time. No ivar is
// declared here, so no private superclass layout is assumed.
@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
- (NSBundle *)bundle;
// 状态区用：按 Root.plist 里的 id 取分组，再刷新它的 footerText。
- (id)specifierForID:(NSString *)identifier;
- (void)reloadSpecifier:(id)specifier;
- (void)reloadSpecifiers;
// 开关/滑块读写都走这两个：自定义"单选"就是靠它们把同一份偏好映射成多行开关。
- (id)readPreferenceValue:(id)specifier;
- (void)setPreferenceValue:(id)value specifier:(id)specifier;
@end
#endif
