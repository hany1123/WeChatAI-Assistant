// 密友隐藏态（conceal）：锁定/临时解锁、摇一摇重新隐藏、离开前台重新隐藏、
// 搜索框输入解锁密码临时显示列表、Face ID 校验、通知拦截/伪装。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@interface WAConceal : NSObject
+ (void)install;
// 是否处于临时解锁（在搜索框输入了解锁密码）状态；解锁期间密友会话与好友临时可见
+ (BOOL)isUnlockedTemporarily;
// 是否处于隐藏生效状态（密友已开启且未临时解锁）
+ (BOOL)isConcealed;
// 立即恢复隐藏（摇一摇 / 离开前台 / 手动）
+ (void)lockNow:(NSString *)reason;
// 临时解锁（密码验证通过后调用）
+ (void)unlockTemporarily:(NSString *)reason;
// Face ID 校验（未开启或设备不支持时直接回调 YES）
+ (void)authenticateWithCompletion:(void (^)(BOOL ok))completion;
// 当前前后台对应的通知策略（0=原生 1=丢弃 2=伪装，见 WAConfig WAVaultNotify*）
+ (NSInteger)notifyModeForCurrentState;
// 通知处理：返回需要投递的 request（drop=YES 表示丢弃不展示）
+ (id)processNotificationRequest:(id)request drop:(BOOL *)outDrop;
@end
