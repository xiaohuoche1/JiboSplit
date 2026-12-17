#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN
// Experimental runtime adapter. A host view is not evidence of delivered touch/keyboard.
@interface JBSHostedApp : NSObject
@property(nonatomic, readonly) NSString *bundleID;
@property(nonatomic, readonly, nullable) UIView *view;
+ (nullable NSString *)unavailableReason;
- (instancetype)initWithBundleID:(NSString *)bundleID;
- (void)startWithCompletion:(void (^)(NSError * _Nullable))completion;
- (void)stop;
@end

@interface JBSController : NSObject
+ (instancetype)shared;
- (void)reloadPreferences;
- (void)closeSession;
@end
NS_ASSUME_NONNULL_END
