#import "WAPrefix.h"

// 密友音视频通话：密友呼入的语音/视频通话自动静默拒绝，并可挂断后自动回复。
@interface WACallGuard : NSObject
+ (void)install;
@end

// 供通知拦截（WAConceal）判断：最近是否刚拦截/静默拒绝过密友来电。
// 用于把未带好友标识的通话类通知（如“未接来电”）也按密友策略拦截/伪装。
BOOL WACallRecentlyHandledHiddenCall(void);
void WACallNoteHiddenCallActive(void);
