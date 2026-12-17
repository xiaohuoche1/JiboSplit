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
@end
#endif
