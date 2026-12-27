#import "WAPrefix.h"

// 密友/隐藏会话未读角标清理：隐藏会话在宿主里仍会累计未读，导致会话红点、
// Tab 角标、应用图标角标以及挂断后的通话记录消息带上未读数。
// 这里在未读计数变更时把隐藏会话强制归零，并主动清零 + 触发宿主重算角标。
@interface WAUnreadGuard : NSObject
+ (void)install;
// 立即可靠地把所有隐藏会话的未读清零并通知宿主刷新角标，返回被清零的会话数
+ (NSUInteger)clearHiddenUnreadCounts;
// 延时多次清理（用于新消息/通话记录写入会话后，宿主可能稍后才更新未读）
+ (void)scheduleClearSoon;
@end
