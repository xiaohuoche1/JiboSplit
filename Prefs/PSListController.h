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
@end
#endif
