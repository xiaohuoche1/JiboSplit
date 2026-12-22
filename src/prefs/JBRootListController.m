//
//  JBRootListController.m
//  季伯分屏 · PreferenceBundle 主控制器
//
//  标准 PreferenceBundle：入口 plist 的 entry 带 bundle / detail / isController，
//  由 Preferences 进程加载 JiboSplit.bundle 并实例化本类；条目全部来自 bundle 内
//  Root.plist，本类只负责把它读进来，不做其它事（保持极小、不碰私有 ivar）。
//
//  没有 .dylib 后缀：Info.plist 的 CFBundleExecutable 就是 JiboSplit，
//  PSListController 的符号在 Preferences 宿主里，链接期走 -undefined dynamic_lookup。
//

#import <UIKit/UIKit.h>

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
@end

@interface JBRootListController : PSListController
@end

@implementation JBRootListController

- (NSArray *)specifiers {
    NSArray *existing = [super specifiers];
    if ([existing isKindOfClass:[NSArray class]] && existing.count > 0) return existing;
    NSArray *loaded = [self loadSpecifiersFromPlistName:@"Root" target:self];
    if ([loaded isKindOfClass:[NSArray class]] && loaded.count > 0) {
        [self setSpecifiers:loaded];
        return loaded;
    }
    return existing;
}

@end
