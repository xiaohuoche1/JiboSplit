#ifndef JBS_H
#define JBS_H

#include <stdbool.h>
#include <sys/types.h>
#include "../Core/JBSSession.h"

#ifdef __OBJC__
#import <UIKit/UIKit.h>
NS_ASSUME_NONNULL_BEGIN
#endif

/* Shared by the runtime adapter and offline tests. A failed operation retains
 * its ownership bit; a later stop retries only the outstanding operations. */
typedef struct {
    bool enabledHost;
    bool changedForeground;
    bool failed;
} JBSCleanupState;

/* Call only AFTER preflight/local settings preparation and immediately BEFORE
 * sending a scene mutation. Exceptions after this point retain the obligation. */
static inline void JBSCleanupBeginForegroundSend(JBSCleanupState *state) {
    state->changedForeground = true;
}

static inline bool JBSCleanupFinishAttempt(JBSCleanupState *state,
                                           bool hostStopped,
                                           bool foregroundRestored) {
    if (hostStopped) state->enabledHost = false;
    if (foregroundRestored) state->changedForeground = false;
    state->failed = state->enabledHost || state->changedForeground;
    return !state->failed;
}

static inline bool JBSCleanupCanStart(const JBSCleanupState *state) {
    return !state->enabledHost && !state->changedForeground && !state->failed;
}

/* Do not complete a stop (and thereby admit replacement hosts) until BOTH
 * native owners have confirmed cleanup. Retrying while Stopping is supported. */
static inline bool JBSCleanupFinishSession(JBSSession *session, uint64_t token,
                                          bool firstStopped, bool secondStopped) {
    if (!firstStopped || !secondStopped) return false;
    if (session->state == JBSSessionIdle) return true;
    return JBSSessionCompleteStop(session, token);
}

#ifdef __OBJC__

/* 失败原因分级：控制器据此决定"重试 / 降级成卡片 / 直接全屏"，
 * 而不是像以前那样按包名猜（微信、美团众包就是这样被永久挡在窗口外的）。 */
typedef NS_ENUM(NSInteger, JBSHostFailure) {
    JBSHostFailureNone = 0,
    JBSHostFailureUnsupported,   // 系统缺接口，重试没意义
    JBSHostFailureProcess,       // 进程拉不起来，多半是用户没手动开过一次
    JBSHostFailureSceneRejected, // scene 被系统拒，换层级可重试
    JBSHostFailurePresenter,     // 呈现器建不出来
    JBSHostFailureNoContent,     // scene 建了但 App 没接画面（强校验应用的典型表现）
    JBSHostFailureException,     // 私有键异常
};

// Experimental runtime adapter. A host view is not evidence of delivered touch/keyboard.
/* 这个 pid 现在装载的是不是 bundleID 这个应用本身。
 * 杀进程前必须过这一关：pid 会被系统复用，杀错一个就是一次注销。 */
BOOL JBSProcessBelongsToBundle(pid_t pid, NSString *bundleID);

@interface JBSHostedApp : NSObject
@property(nonatomic, readonly) NSString *bundleID;
@property(nonatomic, readonly, nullable) UIView *view;
@property(nonatomic, readonly) JBSHostFailure failureKind;
+ (nullable NSString *)unavailableReason;
- (instancetype)initWithBundleID:(NSString *)bundleID;
- (void)startWithCompletion:(void (^)(NSError * _Nullable))completion;
// 先把进程拉起来（两个应用可以先后调用，进程并行启动），建 scene 时就不用再等。
- (void)prepareProcess;
// 面板尺寸变化时同步 scene 的 frame，让应用按面板大小重新布局（不再整体缩放）。
- (void)setPaneFrame:(CGRect)frame;
// 第二个面板用更高层级，避免两个托管 scene 同层互斥。
@property(nonatomic) NSInteger sceneLevel;
// 借用系统窗口模式：由系统正规启动该应用（scene 合法），再把它已渲染的窗口视图
// 接过来等比缩放放进面板。微信、美团众包这类强校验 UIScene 的应用走这条路。
@property(nonatomic) BOOL borrowed;
// 卡片被点一下时回调：由控制器打开该应用的全屏并让位。
@property(nonatomic, copy, nullable) void (^onResumeTap)(void);
@property(nonatomic, readonly) NSInteger pid;   // 我们拉起/接管的进程号，用于一键结束
// 目标应用进程是否还活着（被杀/自杀/崩溃后为 NO）。
- (BOOL)processAlive;
// scene 是否已经真的出画面（contentState==2）。
- (BOOL)sceneIsReady;
// 还没出画面时再推一次 frame+foreground。
- (void)reassertForeground;
// presentationView 里的内容层数：0 表示 App 没接上这个 scene。
- (NSInteger)contentLayerCount;
// 空面板就重挂一次呈现器。
- (void)reattachIfEmpty;
// 按 scene 实际尺寸把画面铺满/等比缩放到面板里。
- (void)fitPresentationView;
// YES only after all owned native changes have been restored; NO is retryable.
@property(nonatomic, readonly) BOOL recoveryFailed;
- (BOOL)stop;
// keep=YES 时只拆掉 scene 和画面，进程留在后台继续跑（由控制器记账，之后「结束」再收）。
- (BOOL)stopKeepingProcess:(BOOL)keep;
@end

/* 引擎每一步都回写到偏好域，设置页「运行状态」里能直接看到卡在哪一步。 */
void JBSTrace(NSString *step);

/* scene 更新闸门：让被系统判成"后台"的托管 scene 也能收到前台更新。
 * 没有活跃会话说时完全不介入（零影响）。 */
void JBSSceneGateInstall(void);
void JBSSceneGateTrack(NSString *bundleID);
void JBSSceneGateClear(void);

@interface JBSController : NSObject
+ (instancetype)shared;
- (void)reloadPreferences;
- (void)closeSession;
@end
NS_ASSUME_NONNULL_END
#endif /* __OBJC__ */
#endif /* JBS_H */
