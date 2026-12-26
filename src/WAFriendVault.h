#import "WAPrefix.h"

// 密友 / 隐藏会话（MiYou 密友功能安全子集）
// 设计原则：只过滤宿主已有的可变会话数组，不构造宿主 cell、不替换 ivar 类型、不改动消息数据。
@interface WAFriendVault : NSObject
+ (void)install;
+ (void)refreshMainSessionList;
+ (void)applyFavoriteTop;
+ (NSString *)sessionIdFromObject:(id)obj;
@end
