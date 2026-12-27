#import "WAPrefix.h"

// 密友 / 隐藏会话（对齐 MiYou 密友功能：密友列表、密群列表、隐藏会话、解锁密码）
// 设计原则：只通过宿主自身的可见性判定 +[MainSessionMgr canShowInMainFrame:] 隐藏会话，
// 不直接删改宿主数组、不构造宿主 cell、不替换 ivar 类型、不改动消息数据；密友不置顶。
@interface WAFriendVault : NSObject
+ (void)install;
+ (void)refreshMainSessionList;
+ (void)clearFavoriteTop;
+ (NSString *)sessionIdFromObject:(id)obj;
// 联系人数据（来自宿主 CContactMgr，带备注名/昵称/拼音首字母/头像地址）
+ (NSArray<NSDictionary *> *)friendsForPicker;
+ (NSArray<NSDictionary *> *)groupsForPicker;
+ (NSArray<NSDictionary *> *)sessionsForPicker;
+ (NSString *)displayNameForSession:(NSString *)session;
// 当前生效的隐藏集合（隐藏会话 + 开启密友后的密友/密群）；临时解锁期间为空
+ (NSSet<NSString *> *)effectiveHiddenSessions;
+ (void)invalidateHiddenCache;
@end
