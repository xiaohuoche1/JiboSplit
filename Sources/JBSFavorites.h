#ifndef JBS_FAVORITES_H
#define JBS_FAVORITES_H

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

/* 收藏的应用 + 最近启动过的分屏组合，存在偏好域 com.jiboteng.split。 */
NSString *JBSAppDisplayName(NSString *bundleID);
UIImage *JBSAppIconImage(NSString *bundleID);

/* 已安装应用清单（[{id,name,proxy}]，按名字排序），面板和选择器共用一份取法。 */
NSArray<NSDictionary *> *JBSInstalledAppList(void);
/* 应用字典里的 proxy 图标数据 / App 包里的 PNG，兜底用。 */
UIImage *JBSAppIconForApp(NSDictionary *app);
/* 图标彻底取不到时画一个首字母色块，保证列表永远有线可点。 */
UIImage *JBSLetterIconImage(NSString *name);

NSArray<NSString *> *JBSStarredApps(void);
BOOL JBSIsStarred(NSString *bundleID);
void JBSToggleStar(NSString *bundleID);

/* 崩过一次的应用：自动记下来，下次默认先问一句。
 * 记录带时间，超过 24 小时自动失效——以前是永久拉黑，一次误判就再也开不出来。 */
NSArray<NSString *> *JBSRiskyApps(void);
// 同一个应用把桌面带崩过几次（用于升级为原生窗格）。
NSInteger JBSCrashCountForBundle(NSString *bundleID);
void JBSBumpCrashCountForBundle(NSString *bundleID);
void JBSClearCrashCountForBundle(NSString *bundleID);
void JBSResetCompatRecordsOnce(void);
void JBSMarkRiskyApp(NSString *bundleID);
void JBSClearRiskyApp(NSString *bundleID);

/* 收藏分三组：0 常用 / 1 工作 / 2 生活。老收藏默认落在「常用」。 */
NSArray<NSString *> *JBSStarGroups(void);
NSInteger JBSStarGroupOf(NSString *bundleID);
void JBSSetStarGroup(NSString *bundleID, NSInteger group);
NSArray<NSString *> *JBSStarredAppsInGroup(NSInteger group);

/* 私有 scene 里确实接不上画面（微信、美团众包这类）的应用：
 * 记下之后该应用默认走系统原生窗格，而不是永远只给一张占位卡片。
 * 用户随时可以在设置页一键清空，重新尝试放进窗口。 */
NSArray<NSString *> *JBSNativeOnlyApps(void);
BOOL JBSIsNativeOnly(NSString *bundleID);
void JBSMarkNativeOnly(NSString *bundleID);
void JBSClearNativeOnly(NSString *bundleID);
void JBSClearAllCompatibilityRecords(void);
/* 启动前写下目标应用；正常出画面就清掉，重启后还留着说明上次把桌面带崩了。 */
NSString *JBSPendingStart(void);
void JBSSetPendingStart(NSString *value);

NSArray<NSDictionary *> *JBSQuickPairs(void);
void JBSAddQuickPair(NSString *first, NSString *second, BOOL floating);
void JBSRemoveQuickPair(NSString *first, NSString *second, BOOL floating);
void JBSPurgeFloatingPairs(void);
NSString *JBSQuickPairLabel(NSDictionary *pair);

#endif
