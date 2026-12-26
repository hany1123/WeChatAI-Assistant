#import "WAPrefix.h"
#import "WAHistory.h"

@interface WACore : NSObject
+ (instancetype)shared;
- (void)installHooks;
- (void)handleIncomingWrap:(id)wrap sessionHint:(NSString *)sessionHint isOutgoingHook:(BOOL)isOutgoingHook;
- (void)sendText:(NSString *)text toSession:(NSString *)session;
- (void)triggerSummaryForSession:(NSString *)session count:(NSInteger)count;
- (void)triggerProactiveForSession:(NSString *)session;
- (void)handleFileHelperTestText:(NSString *)text;
- (NSString *)currentChatSession;
- (NSString *)selfWxid;
@end

NSString *WAFindCurrentChatSession(void);
void WARecordChatSession(NSString *session);
