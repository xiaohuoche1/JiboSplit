#ifndef JBS_FAVORITES_H
#define JBS_FAVORITES_H

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

/* 收藏的应用 + 最近启动过的分屏组合，存在偏好域 com.jiboteng.split。 */
NSString *JBSAppDisplayName(NSString *bundleID);
UIImage *JBSAppIconImage(NSString *bundleID);

NSArray<NSString *> *JBSStarredApps(void);
BOOL JBSIsStarred(NSString *bundleID);
void JBSToggleStar(NSString *bundleID);

NSArray<NSDictionary *> *JBSQuickPairs(void);
void JBSAddQuickPair(NSString *first, NSString *second, BOOL floating);
void JBSRemoveQuickPair(NSString *first, NSString *second, BOOL floating);
void JBSPurgeFloatingPairs(void);
NSString *JBSQuickPairLabel(NSDictionary *pair);

#endif
