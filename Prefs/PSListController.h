#ifndef JBS_PRIVATE_PSLISTCONTROLLER_H
#define JBS_PRIVATE_PSLISTCONTROLLER_H
#import <UIKit/UIKit.h>

// Minimal declaration only: implementation belongs to the system Preferences
// framework. Do not guess its ivar layout; the non-fragile ObjC runtime supplies
// superclass sizing and we resolve the specifier cache by its runtime Ivar.
@interface PSListController : UIViewController
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (NSArray *)specifiers;
- (NSBundle *)bundle;
@end
#endif
