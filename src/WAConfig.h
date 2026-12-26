#import "WAPrefix.h"

@interface WAPersona : NSObject
@property (nonatomic, copy) NSString *pid;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *prompt;
- (instancetype)initWithId:(NSString *)pid name:(NSString *)name prompt:(NSString *)prompt;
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

// 密友 / 隐藏会话（MiYou 密友功能安全子集）
@property (nonatomic, assign) BOOL vaultHideEnabled;
@property (nonatomic, assign) BOOL vaultTopEnabled;
@property (nonatomic, copy) NSString *vaultPassword;
@property (nonatomic, copy) NSArray<NSString *> *vaultHiddenSessions;
@property (nonatomic, copy) NSArray<NSString *> *vaultFavoriteSessions;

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
