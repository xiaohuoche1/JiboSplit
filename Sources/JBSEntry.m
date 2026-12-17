#import "JBS.h"
#import <CoreFoundation/CoreFoundation.h>

static void reload(CFNotificationCenterRef center,void *observer,CFStringRef name,const void *object,CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(),^{ [[JBSController shared] reloadPreferences]; });
}
static void lockChanged(CFNotificationCenterRef center,void *observer,CFStringRef name,const void *object,CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(),^{
        [[JBSController shared] closeSession];
        [[JBSController shared] reloadPreferences];
    });
}
__attribute__((constructor)) static void loadJiboSplit(void) {
    @autoreleasepool {
        if (![NSBundle.mainBundle.bundleIdentifier isEqualToString:@"com.apple.springboard"]) return;
        // scene 闸门已停用：实测"丢弃"系统更新会让托管 scene 卡住不渲染（更黑）。
        // 保留实现备查，但不再安装。
        CFNotificationCenterRef c=CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(c,NULL,reload,CFSTR("com.jiboteng.split/preferences"),NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(c,NULL,lockChanged,CFSTR("com.apple.springboard.lockstate"),NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(c,NULL,lockChanged,CFSTR("com.apple.springboard.lockcomplete"),NULL,CFNotificationSuspensionBehaviorDeliverImmediately);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,3*NSEC_PER_SEC),dispatch_get_main_queue(),^{ [[JBSController shared] reloadPreferences]; });
    }
}
