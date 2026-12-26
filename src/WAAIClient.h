#import "WAPrefix.h"
#import "WAHistory.h"

@interface WAAIClient : NSObject
+ (instancetype)shared;
- (void)chatForSession:(NSString *)session
             onMessage:(WAMessage *)trigger
            completion:(void (^)(NSString *reply, NSError *error))completion;
- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                       maxTokens:(NSInteger)maxTokens
                      completion:(void (^)(NSString *text, NSError *error))completion;
- (void)proactiveMessageForSession:(NSString *)session
                        completion:(void (^)(NSString *text, NSError *error))completion;
- (void)summarizeSession:(NSString *)session
                   count:(NSInteger)count
              completion:(void (^)(NSString *summary, NSError *error))completion;
- (NSString *)endpointURL;
- (void)testConnectionWithCompletion:(void (^)(BOOL ok, NSString *message))completion;
@end
