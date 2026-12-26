#import "WAPrefix.h"

// 聊天记忆与「模仿我」风格画像（按会话持久化到 Documents/WeChatAI/memory/*.json）
@interface WAMemory : NSObject
+ (instancetype)shared;

- (NSString *)memoryForSession:(NSString *)session;
- (NSString *)styleForSession:(NSString *)session;
- (void)setMemory:(NSString *)text forSession:(NSString *)session;
- (void)setStyle:(NSString *)text forSession:(NSString *)session;
- (void)clearForSession:(NSString *)session;

// 从最近聊天自动提炼/更新对对方的长期记忆（内部按轮次节流）
- (void)updateMemoryForSession:(NSString *)session force:(BOOL)force completion:(void (^)(NSString *memory))completion;
// 学习用户本人真实的说话风格
- (void)learnStyleForSession:(NSString *)session completion:(void (^)(NSString *style, NSInteger sampleCount))completion;
// 用户本人真实发送过的消息样本（排除 AI 生成的）
- (NSArray<NSString *> *)mySamplesForSession:(NSString *)session limit:(NSInteger)limit;

// 主动发起话题的每日配额
- (BOOL)consumeProactiveQuotaForSession:(NSString *)session maxPerDay:(NSInteger)maxPerDay;
- (void)rollbackProactiveQuotaForSession:(NSString *)session;
@end
