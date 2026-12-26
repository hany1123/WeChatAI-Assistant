#import "WAPrefix.h"

@interface WAMessage : NSObject
@property (nonatomic, copy) NSString *session;
@property (nonatomic, copy) NSString *senderId;
@property (nonatomic, copy) NSString *senderName;
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) BOOL isSelf;
@property (nonatomic, assign) BOOL isAI;
@property (nonatomic, assign) NSTimeInterval timestamp;
@property (nonatomic, assign) long long svrID;
@property (nonatomic, assign) unsigned int localID;
@property (nonatomic, assign) unsigned int messageType;
@property (nonatomic, copy) NSString *imagePath;   // 图片消息的本地文件路径（视频消息时为首帧/封面图路径）
@property (nonatomic, copy) NSString *videoPath;   // 视频消息的本地文件路径
- (NSDictionary *)toDict;
+ (instancetype)fromDict:(NSDictionary *)dict;
@end

@interface WAHistory : NSObject
+ (instancetype)shared;
- (void)appendMessage:(WAMessage *)msg;
- (NSArray<WAMessage *> *)recentMessagesForSession:(NSString *)session limit:(NSInteger)limit;
- (void)clearSession:(NSString *)session;
- (void)loadFromWeChatForSession:(NSString *)session limit:(NSInteger)limit completion:(void (^)(NSInteger count))completion;
- (NSArray<NSString *> *)knownSessions;
- (NSString *)selfWxid;
- (WAMessage *)messageFromWrap:(id)wrap session:(NSString *)session;
- (NSString *)realImagePathFromWrap:(id)wrap;   // 只找真实图片文件，不含缩略图缓存
- (NSString *)realVideoPathFromWrap:(id)wrap;
@end
