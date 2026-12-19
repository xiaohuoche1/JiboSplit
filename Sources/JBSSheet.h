#ifndef JBS_SHEET_H
#define JBS_SHEET_H

#import <UIKit/UIKit.h>

/* 呼出面板：底部卡片式（不是 modal，也不碰 key window）。
 * 上面挑模式（上下分屏 / 悬浮小窗 / 全屏打开），下面四个标签：常用 / 工作 / 生活 / 全部，直接点应用开始。 */
@interface JBSSplitSheet : UIView
@property(nonatomic) BOOL floatingMode;
/* 「全屏打开」模式：和 floatingMode 互斥，选中应用后直接整屏拉起。 */
@property(nonatomic) BOOL fullScreenOnly;
/* 上下分屏已经选好的第一个应用：列表里置灰、副标题提示再选一个。 */
@property(nonatomic, copy) NSString *pendingFirst;
@property(nonatomic, copy) NSArray<NSString *> *favorites;
@property(nonatomic, copy) NSArray<NSString *> *installed;
@property(nonatomic, copy) void (^onModeChange)(BOOL floating);
@property(nonatomic, copy) void (^onPickApp)(NSString *bundleID, BOOL floating);
@property(nonatomic, copy) void (^onPickFullScreen)(NSString *bundleID);
@property(nonatomic, copy) void (^onClose)(void);
/* 面板里直接管会话：结束掉拉起的应用进程 / 取消当前分屏。 */
@property(nonatomic, copy) void (^onPendingFirst)(NSString *bundleID);  // 上下分屏已选第一个
/* 打开面板就直接进搜索态（顶栏「搜索」用）。 */
@property(nonatomic) BOOL startInSearch;
/* 打开面板后立刻展开搜索条和键盘。 */
- (void)beginSearch;
@property(nonatomic, copy) void (^onKill)(void);
@property(nonatomic, copy) void (^onCancelSession)(void);
+ (instancetype)showIn:(UIView *)host
              floating:(BOOL)floating
             favorites:(NSArray<NSString *> *)favorites
             installed:(NSArray<NSString *> *)installed
          pendingFirst:(NSString *)pendingFirst;
- (void)dismiss;
@end

#endif
