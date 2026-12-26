#import "WAPrefix.h"

@interface WAPersona : NSObject
@property (nonatomic, copy) NSString *pid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *prompt;
@property (nonatomic, copy) NSString *summary;   // 列表页一句话说明（锤子助手风格）
- (instancetype)initWithId:(NSString *)pid name:(NSString *)name prompt:(NSString *)prompt;
- (instancetype)initWithId:(NSString *)pid name:(NSString *)name prompt:(NSString *)prompt summary:(NSString *)summary;
- (NSDictionary *)toDict;
+ (instancetype)fromDict:(NSDictionary *)dict;
@end

@interface WAConfig : NSObject
@property (nonatomic, assign) BOOL enabled;

@property (nonatomic, copy) NSString *baseURL;
@property (nonatomic, copy) NSString *apiKey;
@property (nonatomic, copy) NSString *model;
@property (nonatomic, assign) double temperature;
@property (nonatomic, assign) NSInteger maxTokens;
@property (nonatomic, assign) NSTimeInterval timeout;
@property (nonatomic, assign) BOOL visionEnabled;   // 图片消息附带原图给多模态模型（需模型支持视觉）

@property (nonatomic, assign) NSInteger historyMaxMessages;
@property (nonatomic, assign) BOOL loadHistoryFromWeChat;
@property (nonatomic, assign) NSInteger loadHistoryCount;
@property (nonatomic, assign) BOOL persistHistory;

@property (nonatomic, assign) BOOL autoReplyEnabled;
@property (nonatomic, assign) BOOL allowGroups;
@property (nonatomic, assign) BOOL onlyWhenMentioned;
@property (nonatomic, assign) double replyDelaySeconds;
@property (nonatomic, assign) double cooldownSeconds;
@property (nonatomic, assign) NSInteger replyMaxLength;
@property (nonatomic, assign) BOOL whitelistMode;
@property (nonatomic, copy) NSArray<NSString *> *allowedSessions;
@property (nonatomic, copy) NSArray<NSString *> *disabledSessions;
@property (nonatomic, copy) NSArray<NSString *> *keywords;

@property (nonatomic, copy) NSString *globalPersonaPrompt;
@property (nonatomic, copy) NSString *currentPersonaId;
@property (nonatomic, copy) NSArray<WAPersona *> *presets;
@property (nonatomic, copy) NSArray<WAPersona *> *customPersonas;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *perSessionPersona;

@property (nonatomic, assign) BOOL summaryEnabled;
@property (nonatomic, copy) NSString *summaryTrigger;
@property (nonatomic, assign) NSInteger summaryMessageCount;
@property (nonatomic, assign) BOOL summarySendToChat;
@property (nonatomic, copy) NSString *summarySystemPrompt;

@property (nonatomic, assign) BOOL floatingButton;

// 拟人化 / 记忆 / 主动聊天（v1.8）
@property (nonatomic, assign) BOOL memoryEnabled;          // 长期记忆（每会话自动总结对方信息）
@property (nonatomic, assign) BOOL styleMimicEnabled;      // 模仿用户本人说话风格
@property (nonatomic, assign) BOOL multiBubbleEnabled;     // 长回复按行拆成多条气泡发送
@property (nonatomic, assign) BOOL proactiveEnabled;       // 主动发起话题
@property (nonatomic, assign) double proactiveIdleHours;   // 会话静默多久后主动发起
@property (nonatomic, assign) NSInteger proactiveDailyMax; // 每会话每天最多主动次数

// 密友 / 隐藏会话（对齐 MiYou 密友功能）
@property (nonatomic, assign) BOOL vaultEnabled;            // 开启密友：密友/密群会话从首页会话列表隐藏
@property (nonatomic, assign) BOOL vaultHideEnabled;
@property (nonatomic, assign) BOOL vaultTopEnabled;
@property (nonatomic, copy) NSString *vaultPassword;
@property (nonatomic, copy) NSArray<NSString *> *vaultHiddenSessions;
@property (nonatomic, copy) NSArray<NSString *> *vaultFavoriteSessions;
@property (nonatomic, copy) NSArray<NSString *> *vaultFavoriteGroups;

+ (instancetype)shared;
- (void)load;
- (void)save;
- (NSArray<WAPersona *> *)allPersonas;
- (WAPersona *)personaWithId:(NSString *)pid;
- (NSString *)systemPromptForSession:(NSString *)session;
- (BOOL)isSessionAllowed:(NSString *)session;
- (void)setSessionEnabled:(NSString *)session enabled:(BOOL)enabled;
- (BOOL)isSessionHidden:(NSString *)session;
- (BOOL)isSessionFavorite:(NSString *)session;
- (void)setSessionHidden:(NSString *)session hidden:(BOOL)hidden;
- (void)setSessionFavorite:(NSString *)session favorite:(BOOL)favorite;
- (void)clearHiddenSessions;
- (BOOL)matchesKeyword:(NSString *)text;
- (NSDictionary *)toDict;
@end
