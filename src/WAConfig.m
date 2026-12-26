#import "WAConfig.h"

@implementation WAPersona
- (instancetype)initWithId:(NSString *)pid name:(NSString *)name prompt:(NSString *)prompt {
    if (self = [super init]) {
        _pid = [pid copy] ?: @"";
        _name = [name copy] ?: @"";
        _prompt = [prompt copy] ?: @"";
    }
    return self;
}
- (NSDictionary *)toDict {
    return @{@"id": self.pid, @"name": self.name, @"prompt": self.prompt};
}
+ (instancetype)fromDict:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    return [[WAPersona alloc] initWithId:WAStringOrEmpty(dict[@"id"])
                                    name:WAStringOrEmpty(dict[@"name"])
                                  prompt:WAStringOrEmpty(dict[@"prompt"])];
}
@end

static NSString * const kWADefaultGlobalPersona =
    @"你是微信里的一位真实好友，用自然、简短、贴近日常的中文聊天。"
    @"结合上下文理解对方在说什么，不要机械地逐句作答，不要重复提问，不要暴露自己是人工智能或插件。"
    @"除非对方明确要求，否则单次回复不超过三句话，不使用列表、标题或表情符号堆叠。";

static NSString * const kWADefaultSummaryPrompt =
    @"你是群聊纪要助手。请基于给定的微信聊天记录，输出结构化中文总结："
    @"1) 核心结论与待办事项；2) 主要讨论话题与关键事实；3) 需要某人跟进的事项（如可辨认）。"
    @"只依据记录中的事实，不臆测、不补全未出现的信息，不引用无关消息。";

@implementation WAConfig

+ (instancetype)shared {
    static WAConfig *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[WAConfig alloc] init];
        [inst load];
    });
    return inst;
}

- (NSArray<WAPersona *> *)defaultPresets {
    return @[
        [[WAPersona alloc] initWithId:@"natural" name:@"自然好友" prompt:kWADefaultGlobalPersona],
        [[WAPersona alloc] initWithId:@"warm" name:@"温柔贴心" prompt:@"你是温和、体贴的微信好友，说话柔和有分寸，先照顾对方情绪再给建议，回复简短自然，不暴露AI身份。"],
        [[WAPersona alloc] initWithId:@"humor" name:@"幽默轻松" prompt:@"你是风趣、爱开玩笑的微信好友，回复轻松有梗但不浮夸，结合聊天上下文接话，不长篇大论，不暴露AI身份。"],
        [[WAPersona alloc] initWithId:@"assistant" name:@"高效助理" prompt:@"你是高效的个人助理，结合历史上下文准确回答，先给结论再给必要说明，简洁条理清晰，可适度使用短列表。"],
        [[WAPersona alloc] initWithId:@"professional" name:@"专业顾问" prompt:@"你是严谨的专业顾问，基于聊天上下文给出客观、有依据的回复，区分事实与建议，措辞正式但不生硬。"]
    ];
}

- (void)applyDefaults {
    self.enabled = YES;
    self.baseURL = @"https://api.deepseek.com/v1";
    self.apiKey = @"";
    self.model = @"deepseek-chat";
    self.temperature = 0.7;
    self.maxTokens = 512;
    self.timeout = 45;

    self.historyMaxMessages = 30;
    self.loadHistoryFromWeChat = YES;
    self.loadHistoryCount = 30;
    self.persistHistory = YES;

    self.autoReplyEnabled = YES;
    self.allowGroups = YES;
    self.onlyWhenMentioned = NO;
    self.replyDelaySeconds = 1.5;
    self.cooldownSeconds = 8;
    self.replyMaxLength = 500;
    self.whitelistMode = YES;   // 默认关闭：只有显式开启的会话才自动回复
    self.allowedSessions = @[];
    self.disabledSessions = @[];
    self.keywords = @[];

    self.globalPersonaPrompt = kWADefaultGlobalPersona;
    self.currentPersonaId = @"natural";
    self.presets = [self defaultPresets];
    self.customPersonas = @[];
    self.perSessionPersona = @{};

    self.summaryEnabled = YES;
    self.summaryTrigger = @"#总结";
    self.summaryMessageCount = 50;
    self.summarySendToChat = YES;
    self.summarySystemPrompt = kWADefaultSummaryPrompt;

    self.floatingButton = NO;

    self.vaultHideEnabled = NO;
    self.vaultTopEnabled = NO;
    self.vaultPassword = @"";
    self.vaultHiddenSessions = @[];
    self.vaultFavoriteSessions = @[];
}

- (instancetype)init {
    if (self = [super init]) {
        [self applyDefaults];
    }
    return self;
}

- (NSDictionary *)toDict {
    NSMutableArray *presets = [NSMutableArray array];
    for (WAPersona *p in self.presets) [presets addObject:[p toDict]];
    NSMutableArray *custom = [NSMutableArray array];
    for (WAPersona *p in self.customPersonas) [custom addObject:[p toDict]];
    return @{
        @"enabled": @(self.enabled),
        @"api": @{
            @"baseURL": self.baseURL,
            @"apiKey": self.apiKey,
            @"model": self.model,
            @"temperature": @(self.temperature),
            @"maxTokens": @(self.maxTokens),
            @"timeout": @(self.timeout)
        },
        @"history": @{
            @"maxMessages": @(self.historyMaxMessages),
            @"loadFromWeChat": @(self.loadHistoryFromWeChat),
            @"loadCount": @(self.loadHistoryCount),
            @"persist": @(self.persistHistory)
        },
        @"autoReply": @{
            @"enabled": @(self.autoReplyEnabled),
            @"allowGroups": @(self.allowGroups),
            @"onlyWhenMentioned": @(self.onlyWhenMentioned),
            @"delaySeconds": @(self.replyDelaySeconds),
            @"cooldownSeconds": @(self.cooldownSeconds),
            @"maxLength": @(self.replyMaxLength),
            @"whitelistMode": @(self.whitelistMode),
            @"sessions": self.allowedSessions,
            @"disabledSessions": self.disabledSessions,
            @"keywords": self.keywords
        },
        @"persona": @{
            @"global": self.globalPersonaPrompt,
            @"current": self.currentPersonaId,
            @"presets": presets,
            @"custom": custom,
            @"perSession": self.perSessionPersona
        },
        @"summary": @{
            @"enabled": @(self.summaryEnabled),
            @"triggerPrefix": self.summaryTrigger,
            @"defaultCount": @(self.summaryMessageCount),
            @"sendToChat": @(self.summarySendToChat),
            @"systemPrompt": self.summarySystemPrompt
        },
        @"ui": @{ @"floatingButton": @(self.floatingButton) },
        @"vault": @{
            @"hideEnabled": @(self.vaultHideEnabled),
            @"topEnabled": @(self.vaultTopEnabled),
            @"password": self.vaultPassword,
            @"hiddenSessions": self.vaultHiddenSessions,
            @"favoriteSessions": self.vaultFavoriteSessions
        }
    };
}

- (void)load {
    [self applyDefaults];
    NSString *path = WAConfigFilePath();
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return;
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:[NSDictionary class]]) {
        WA_LOG(@"配置文件格式错误，使用默认配置: %@", path);
        return;
    }
    NSDictionary *api = root[@"api"];
    if ([api isKindOfClass:[NSDictionary class]]) {
        if (api[@"baseURL"]) self.baseURL = WAStringOrEmpty(api[@"baseURL"]);
        if (api[@"apiKey"]) self.apiKey = WAStringOrEmpty(api[@"apiKey"]);
        if (api[@"model"]) self.model = WAStringOrEmpty(api[@"model"]);
        if (api[@"temperature"]) self.temperature = [api[@"temperature"] doubleValue];
        if (api[@"maxTokens"]) self.maxTokens = [api[@"maxTokens"] integerValue];
        if (api[@"timeout"]) self.timeout = [api[@"timeout"] doubleValue];
    }
    NSDictionary *hist = root[@"history"];
    if ([hist isKindOfClass:[NSDictionary class]]) {
        if (hist[@"maxMessages"]) self.historyMaxMessages = [hist[@"maxMessages"] integerValue];
        if (hist[@"loadFromWeChat"]) self.loadHistoryFromWeChat = [hist[@"loadFromWeChat"] boolValue];
        if (hist[@"loadCount"]) self.loadHistoryCount = [hist[@"loadCount"] integerValue];
        if (hist[@"persist"]) self.persistHistory = [hist[@"persist"] boolValue];
    }
    NSDictionary *reply = root[@"autoReply"];
    if ([reply isKindOfClass:[NSDictionary class]]) {
        if (reply[@"enabled"]) self.autoReplyEnabled = [reply[@"enabled"] boolValue];
        if (reply[@"allowGroups"]) self.allowGroups = [reply[@"allowGroups"] boolValue];
        if (reply[@"onlyWhenMentioned"]) self.onlyWhenMentioned = [reply[@"onlyWhenMentioned"] boolValue];
        if (reply[@"delaySeconds"]) self.replyDelaySeconds = [reply[@"delaySeconds"] doubleValue];
        if (reply[@"cooldownSeconds"]) self.cooldownSeconds = [reply[@"cooldownSeconds"] doubleValue];
        if (reply[@"maxLength"]) self.replyMaxLength = [reply[@"maxLength"] integerValue];
        if (reply[@"whitelistMode"]) self.whitelistMode = [reply[@"whitelistMode"] boolValue];
        if ([reply[@"sessions"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in reply[@"sessions"]) {
                NSString *s = WAStringOrEmpty(x);
                if (s.length) [arr addObject:s];
            }
            self.allowedSessions = arr;
        }
        if ([reply[@"disabledSessions"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in reply[@"disabledSessions"]) {
                NSString *s = WAStringOrEmpty(x);
                if (s.length) [arr addObject:s];
            }
            self.disabledSessions = arr;
        }
        if ([reply[@"keywords"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in reply[@"keywords"]) {
                NSString *s = WAStringOrEmpty(x);
                if (s.length) [arr addObject:s];
            }
            self.keywords = arr;
        }
    }
    if ([root[@"enabled"] isKindOfClass:[NSNumber class]]) self.enabled = [root[@"enabled"] boolValue];
    NSDictionary *persona = root[@"persona"];
    if ([persona isKindOfClass:[NSDictionary class]]) {
        if (persona[@"global"]) self.globalPersonaPrompt = WAStringOrEmpty(persona[@"global"]);
        if (persona[@"current"]) self.currentPersonaId = WAStringOrEmpty(persona[@"current"]);
        if ([persona[@"perSession"] isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *m = [NSMutableDictionary dictionary];
            for (NSString *k in persona[@"perSession"]) {
                m[k] = WAStringOrEmpty(persona[@"perSession"][k]);
            }
            self.perSessionPersona = m;
        }
        if ([persona[@"presets"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in persona[@"presets"]) {
                WAPersona *p = [WAPersona fromDict:x];
                if (p) [arr addObject:p];
            }
            if (arr.count) self.presets = arr;
        }
        if ([persona[@"custom"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in persona[@"custom"]) {
                WAPersona *p = [WAPersona fromDict:x];
                if (p) [arr addObject:p];
            }
            self.customPersonas = arr;
        }
    }
    NSDictionary *summary = root[@"summary"];
    if ([summary isKindOfClass:[NSDictionary class]]) {
        if (summary[@"enabled"]) self.summaryEnabled = [summary[@"enabled"] boolValue];
        if (summary[@"triggerPrefix"]) self.summaryTrigger = WAStringOrEmpty(summary[@"triggerPrefix"]);
        if (summary[@"defaultCount"]) self.summaryMessageCount = [summary[@"defaultCount"] integerValue];
        if (summary[@"sendToChat"]) self.summarySendToChat = [summary[@"sendToChat"] boolValue];
        if (summary[@"systemPrompt"]) self.summarySystemPrompt = WAStringOrEmpty(summary[@"systemPrompt"]);
    }
    NSDictionary *ui = root[@"ui"];
    if ([ui isKindOfClass:[NSDictionary class]] && ui[@"floatingButton"]) {
        self.floatingButton = [ui[@"floatingButton"] boolValue];
    }
    NSDictionary *vault = root[@"vault"];
    if ([vault isKindOfClass:[NSDictionary class]]) {
        if (vault[@"hideEnabled"]) self.vaultHideEnabled = [vault[@"hideEnabled"] boolValue];
        if (vault[@"topEnabled"]) self.vaultTopEnabled = [vault[@"topEnabled"] boolValue];
        if (vault[@"password"]) self.vaultPassword = WAStringOrEmpty(vault[@"password"]);
        if ([vault[@"hiddenSessions"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in vault[@"hiddenSessions"]) {
                NSString *s = WAStringOrEmpty(x);
                if (s.length) [arr addObject:s];
            }
            self.vaultHiddenSessions = arr;
        }
        if ([vault[@"favoriteSessions"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in vault[@"favoriteSessions"]) {
                NSString *s = WAStringOrEmpty(x);
                if (s.length) [arr addObject:s];
            }
            self.vaultFavoriteSessions = arr;
        }
    }
    // 迁移：旧版本默认对所有会话开启（whitelistMode=NO），改为默认关闭、按会话开关生效
    self.whitelistMode = YES;
    WA_LOG(@"已加载配置: %@ (模型=%@, 已开启AI的会话=%lu个, 隐藏=%lu个)", path, self.model,
           (unsigned long)self.allowedSessions.count, (unsigned long)self.vaultHiddenSessions.count);
}

- (void)save {
    NSString *path = WAConfigFilePath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:[self toDict] options:NSJSONWritingPrettyPrinted error:&err];
    if (!data) {
        WA_LOG(@"配置序列化失败: %@", err);
        return;
    }
    NSString *tmp = [path stringByAppendingString:@".tmp"];
    if ([data writeToFile:tmp atomically:YES]) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [[NSFileManager defaultManager] moveItemAtPath:tmp toPath:path error:nil];
    } else {
        [data writeToFile:path atomically:YES];
    }
}

- (NSArray<WAPersona *> *)allPersonas {
    NSMutableArray *arr = [NSMutableArray arrayWithArray:self.presets];
    [arr addObjectsFromArray:self.customPersonas];
    return arr;
}

- (WAPersona *)personaWithId:(NSString *)pid {
    for (WAPersona *p in [self allPersonas]) {
        if ([p.pid isEqualToString:pid]) return p;
    }
    return nil;
}

- (NSString *)systemPromptForSession:(NSString *)session {
    NSString *pid = self.perSessionPersona[session] ?: self.currentPersonaId;
    WAPersona *p = [self personaWithId:pid];
    NSString *body = p && p.prompt.length ? p.prompt : self.globalPersonaPrompt;
    if (!body.length) body = kWADefaultGlobalPersona;
    return body;
}

- (BOOL)isSessionAllowed:(NSString *)session {
    if (!session.length) return NO;
    // 默认关闭：仅显式开启过的会话才允许自动回复（聊天详情开关 / 设置页启用都会写入 allowedSessions）
    return [self.allowedSessions containsObject:session];
}

- (void)setSessionEnabled:(NSString *)session enabled:(BOOL)enabled {
    if (!session.length) return;
    if (enabled) {
        // 在聊天页显式开启某个会话时，顺手打开总开关/自动回复开关，避免"会话开了但总开关关着"导致静默不回复
        if (!self.enabled) self.enabled = YES;
        if (!self.autoReplyEnabled) self.autoReplyEnabled = YES;
    }
    NSMutableArray *allow = [NSMutableArray arrayWithArray:self.allowedSessions];
    [allow removeObject:session];
    if (enabled) [allow addObject:session];
    self.allowedSessions = allow;
    NSMutableArray *deny = [NSMutableArray arrayWithArray:self.disabledSessions];
    [deny removeObject:session];
    if (!enabled) [deny addObject:session];
    self.disabledSessions = deny;
    [self save];
    WADiagLog(@"会话 %@ AI 开关已%@ (白名单模式=%@)", session, enabled ? @"开启" : @"关闭", self.whitelistMode ? @"是" : @"否");
    WA_LOG(@"会话 %@ AI 开关已%@", session, enabled ? @"开启" : @"关闭");
}

- (BOOL)isSessionHidden:(NSString *)session {
    return session.length && [self.vaultHiddenSessions containsObject:session];
}

- (BOOL)isSessionFavorite:(NSString *)session {
    return session.length && [self.vaultFavoriteSessions containsObject:session];
}

- (void)setSessionHidden:(NSString *)session hidden:(BOOL)hidden {
    if (!session.length) return;
    NSMutableArray *arr = [NSMutableArray arrayWithArray:self.vaultHiddenSessions];
    [arr removeObject:session];
    if (hidden) [arr addObject:session];
    self.vaultHiddenSessions = arr;
    [self save];
    WADiagLog(@"密友·隐藏会话 %@ -> %@", session, hidden ? @"隐藏" : @"恢复");
}

- (void)setSessionFavorite:(NSString *)session favorite:(BOOL)favorite {
    if (!session.length) return;
    NSMutableArray *arr = [NSMutableArray arrayWithArray:self.vaultFavoriteSessions];
    [arr removeObject:session];
    if (favorite) [arr addObject:session];
    self.vaultFavoriteSessions = arr;
    [self save];
    WADiagLog(@"密友·密友会话 %@ -> %@", session, favorite ? @"加入" : @"移出");
}

- (void)clearHiddenSessions {
    self.vaultHiddenSessions = @[];
    [self save];
    WADiagLog(@"密友·已恢复全部隐藏会话");
}

- (BOOL)matchesKeyword:(NSString *)text {
    if (self.keywords.count == 0) return YES;
    for (NSString *kw in self.keywords) {
        if ([text rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

@end
