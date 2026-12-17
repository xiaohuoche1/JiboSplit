#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>

// Runtime PSListController subclass avoids depending on private Preferences
// headers and linker stubs. Apple compiler still required for the tweak's own
// native UIKit subclasses and correct arm64e metadata.
@protocol JBSPSPage <NSObject>
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
@end
static NSBundle *panel;
static char specKey;
static id bundle(id self,SEL cmd) { return panel; }
static id specifiers(id self,SEL cmd) {
    id rows=objc_getAssociatedObject(self,&specKey);
    if (!rows) {
        rows=[(id<JBSPSPage>)self loadSpecifiersFromPlistName:@"Root" target:self];
        if (rows) objc_setAssociatedObject(self,&specKey,rows,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return rows;
}
__attribute__((constructor)) static void setup(void) {
    @autoreleasepool {
        Class base=NSClassFromString(@"PSListController");
        if (!base || NSClassFromString(@"JBSplitPrefsController")) return;
        panel=[NSBundle bundleWithIdentifier:@"com.jiboteng.split.prefs"];
        Class cls=objc_allocateClassPair(base,"JBSplitPrefsController",0);
        if (!cls) return;
        class_addMethod(cls,@selector(specifiers),(IMP)specifiers,"@@:");
        class_addMethod(cls,NSSelectorFromString(@"bundle"),(IMP)bundle,"@@:");
        objc_registerClassPair(cls);
    }
}
