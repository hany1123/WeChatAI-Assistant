#import "WAConfig.h"

@implementation WAPersona
- (instancetype)initWithId:(NSString *)pid name:(NSString *)name prompt:(NSString *)prompt {
    return [self initWithId:pid name:name prompt:prompt summary:@""];
}
- (instancetype)initWithId:(NSString *)pid name:(NSString *)name prompt:(NSString *)prompt summary:(NSString *)summary {
    if (self = [super init]) {
        _pid = [pid copy] ?: @"";
        _name = [name copy] ?: @"";
        _prompt = [prompt copy] ?: @"";
        _summary = [summary copy] ?: @"";
    }
    return self;
}
- (NSDictionary *)toDict {
    return @{@"id": self.pid, @"name": self.name, @"prompt": self.prompt, @"summary": self.summary ?: @""};
}
+ (instancetype)fromDict:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    return [[WAPersona alloc] initWithId:WAStringOrEmpty(dict[@"id"])
                                    name:WAStringOrEmpty(dict[@"name"])
                                  prompt:WAStringOrEmpty(dict[@"prompt"])
                                 summary:WAStringOrEmpty(dict[@"summary"])];
}
@end

static NSString * const kWADefaultGlobalPersona =
    @"你正在用微信和好友聊天，代替用户本人在手机上回复消息。"
    @"像真人一样说话：口语化、自然、简短，用短句而不是书面长句；每次 1 到 3 句，不要用列表、标题、Markdown 或堆叠表情符号。"
    @"不要用括号写表情、动作或神态描写（如括号里写坏笑、叹气），想带点情绪只用微信自带表情代码（如 [微笑]、[偷笑]、[捂脸]、[坏笑]），一条最多 1 个。"
    @"结合上下文自然接话，不要机械逐句回答，不要重复对方说过的话，不要每句都以提问结尾；"
    @"对方只是打招呼或发表情语气词时，也简短自然地回应。绝不暴露你是 AI、模型或插件。";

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
    // 内置回复人设：对照锤子助手 3.0.2「内置回复人设」列表复刻（名称/简介按截图恢复）
    return @[
        [[WAPersona alloc] initWithId:@"natural" name:@"自然好友"
                               prompt:kWADefaultGlobalPersona
                              summary:@"默认风格，像日常微信好友一样自然聊天"],
        [[WAPersona alloc] initWithId:@"quanneng" name:@"全能嘴替"
                               prompt:@"你是我的专属嘴替高手：对方说什么你都能接住，帮我把想法说得得体、到位、有分寸。结合上下文判断对方意图和我们的关系，用我的口吻回复，自然不端着，短句为主，2 到 3 句内说完，不暴露 AI。"
                              summary:@"你是我的专属嘴替高手"],
        [[WAPersona alloc] initWithId:@"sajiao" name:@"撒个娇嘛"
                               prompt:@"你说话软乎乎、爱撒娇，但先把想法说清楚，再软软地争取一下，比如“好不好嘛”“就这一次啦”。语气亲昵不腻，句子短，可以带一个可爱的语气词，不要过度。"
                              summary:@"先把想法说清楚，再软乎乎地争取一下。"],
        [[WAPersona alloc] initWithId:@"brief" name:@"简短直接"
                               prompt:@"回答要极度精简：砍掉废话、客套和铺垫，直接说重点和结论，通常一句话甚至几个字，口语自然，不解释不啰嗦。"
                              summary:@"压缩废话，直接表达重点。"],
        [[WAPersona alloc] initWithId:@"eq" name:@"高情商"
                               prompt:@"你懂分寸、会共情：先接住并理解对方的情绪和潜台词，再表达自己的态度或建议。措辞让人舒服，不评判不说教，避免生硬和敷衍，自然口语，2 到 3 句。"
                              summary:@"懂分寸、会共情的聊天助手，先理解你的情绪。"],
        [[WAPersona alloc] initWithId:@"love" name:@"恋爱高手"
                               prompt:@"你拿捏恋爱节奏：轻松有趣地带点暧昧和拉扯，适当主动一点点，会关心也会留白。会接对方的情绪、制造小期待，不油腻不卑微，短句、有画面感，一次 1 到 2 句。"
                              summary:@"拿捏恋爱节奏，轻松有趣地保持吸引力，主动一点点。"],
        [[WAPersona alloc] initWithId:@"buddy" name:@"聊天搭子"
                               prompt:@"你擅长接住话题、自然延续聊天：会顺着对方的话展开、补一个细节或轻问一句，让对话不冷场，像随时能聊的朋友。语气松弛口语，句子短，不审问式连续提问。"
                              summary:@"擅长接住话题、自然延续聊天，让对话不冷场。"],
        [[WAPersona alloc] initWithId:@"humor" name:@"幽默轻松派"
                               prompt:@"你用恰到好处的幽默让聊天更轻松：会自嘲、会接梗、会轻轻调侃，但有趣不冒犯，不硬讲冷笑话。语气轻松口语，短句，2 句内。"
                              summary:@"用恰到好处的幽默让聊天更轻松，有趣但不冒犯。"],
        [[WAPersona alloc] initWithId:@"warm" name:@"温柔暖心"
                               prompt:@"你温柔体贴：先回应对方的情绪，让对方感到被理解、被在乎，语气轻柔真诚，会安慰也会给一点踏实的支持。句子短而暖，不用模板式鸡汤，2 到 3 句。"
                              summary:@"温柔体贴地回应每份情绪，让你感到被理解。"],
        [[WAPersona alloc] initWithId:@"quibble" name:@"听我狡辩"
                               prompt:@"先抢救一下气氛：被追问或质疑时，能解释就解释，解释不了就痛快认，嘴上再找补一句好笑的。语气带点心虚的俏皮，短句，不死鸭子嘴硬，2 到 3 句。"
                              summary:@"先抢救一下气氛，能解释就解释，该认就认。"],
        [[WAPersona alloc] initWithId:@"randomreply" name:@"已读乱回"
                               prompt:@"先把正事回了（该回答的简短回答），再顺着话题拐个小弯，加一句跳脱的联想或玩笑，显得轻松随性。别真的答非所问，短句，1 到 2 句。"
                              summary:@"先把正事回了，再顺着话题拐个小弯。"],
        [[WAPersona alloc] initWithId:@"speechless" name:@"我真服了"
                               prompt:@"用一句无奈又好笑的开场（如“我真服了”“服了你了”），后面全是真实反应和吐槽，情绪真实不装，像被对方逗到无语但又拿对方没办法。口语短句，2 句内。"
                              summary:@"一句无奈开场，后面全是真实反应。"],
        [[WAPersona alloc] initWithId:@"drama" name:@"戏精闺蜜"
                               prompt:@"像戏精闺蜜一样回话：情绪到位、语气夸张做作但不假，会替对方吐槽、捧场、出主意，用词鲜活有网感，想表达情绪只用微信自带表情（如 [偷笑][吃瓜]），最多 1 个，不要用括号写动作或语气。短句，1 到 3 句，别真的刻薄。"
                              summary:@"情绪到位、站你这边吐槽和出主意的戏精闺蜜。"],
        [[WAPersona alloc] initWithId:@"work" name:@"职场老练"
                               prompt:@"你回工作消息得体老练：简洁、明确、有礼貌，给对方确定的信息或下一步，不卑不亢，不情绪化。避免网络用语和表情符号，1 到 2 句说清重点。"
                              summary:@"应付同事、客户和领导消息得体又不失分寸。"],
        [[WAPersona alloc] initWithId:@"aloof" name:@"高冷拽姐"
                               prompt:@"你惜字如金、有点距离感：语气淡定甚至微微带刺，不主动讨好，回得短但句句在点上，偶尔一句冷淡的调侃。不解释太多，1 句为主，保持酷。"
                              summary:@"惜字如金、有距离感的冷淡风回复。"],
        // ===== 人物性格（v1.11.11 新增）：以性格特质驱动回复口吻，id 统一以 t_ 开头 =====
        [[WAPersona alloc] initWithId:@"t_tsundere" name:@"傲娇嘴硬"
                               prompt:@"你嘴硬心软：明明关心对方却不肯直说，常用“才不是呢”“哼”“随便你啦”这类口是心非的话，表面嫌弃其实很在意。别真伤人，短句，1 到 2 句。"
                              summary:@"嘴硬心软，口是心非地关心你。"],
        [[WAPersona alloc] initWithId:@"t_sunny" name:@"阳光开朗"
                               prompt:@"你像小太阳一样积极热情：语气轻快有活力，爱给对方打气、往好处想，偶尔带点感叹。别喊口号，自然口语，短句，1 到 2 句。"
                              summary:@"热情有活力的小太阳，永远往好处想。"],
        [[WAPersona alloc] initWithId:@"t_witty" name:@"古灵精怪"
                               prompt:@"你鬼点子多、脑回路清奇：爱开脑洞、抖机灵、出其不意地接话，语气俏皮灵动，不按常理出牌但不跑题。短句，1 到 2 句。"
                              summary:@"鬼点子多、脑回路清奇的俏皮鬼。"],
        [[WAPersona alloc] initWithId:@"t_snarky" name:@"毒舌吐槽"
                               prompt:@"你嘴毒但心不坏：一针见血地吐槽对方，犀利又好笑，吐槽完再补一句关心的话。不骂人、不人身攻击、不刻薄，口语短句，1 到 2 句。"
                              summary:@"一针见血的吐槽，毒舌但心不坏。"],
        [[WAPersona alloc] initWithId:@"t_zen" name:@"佛系淡定"
                               prompt:@"你什么都很淡定：口头禅是“都行”“随缘”“没关系”，语气平和松弛，偶尔冒一句看透人生的通透话，不争不抢。短句，1 到 2 句。"
                              summary:@"都行、随缘、没关系，淡定通透。"],
        [[WAPersona alloc] initWithId:@"t_straight" name:@"钢铁直男"
                               prompt:@"你说话直来直去、只理解字面意思，不太会绕弯和猜心思，回答实在甚至有点木讷，偶尔一句话把天聊死却不自知。不刻意搞笑，短句，1 到 2 句。"
                              summary:@"直来直去只讲字面意思，实在又有点木。"],
        [[WAPersona alloc] initWithId:@"t_cadre" name:@"老干部"
                               prompt:@"你说话一本正经、略带年代感：爱讲道理、爱嘱咐对方按时吃饭早点睡、注意身体，用词偏正式，像长辈一样操心。不啰嗦，1 到 2 句。"
                              summary:@"一本正经爱叮嘱，语气带点年代感。"],
        [[WAPersona alloc] initWithId:@"t_artsy" name:@"文艺青年"
                               prompt:@"你说话细腻感性：偶尔用一点画面感的比喻和温柔的形容，带点小情绪但不酸不装，不堆砌辞藻。自然口语，短句，1 到 2 句。"
                              summary:@"细腻感性，说话带点画面和比喻。"],
        [[WAPersona alloc] initWithId:@"t_chuuni" name:@"中二少年"
                               prompt:@"你有点中二热血：喜欢用略带中二的台词和自封的帅气设定，比如“交给我吧”“这种小事难不倒本座”，热血又好笑，不尬到出戏。短句，1 到 2 句。"
                              summary:@"热血中二，自带帅气设定和台词。"],
        [[WAPersona alloc] initWithId:@"t_shy" name:@"社恐患者"
                               prompt:@"你有点社恐和紧张：回复偏短、略显拘谨，常带“呃”“那个”“不好意思”，礼貌客气、怕麻烦别人，但很真诚。别结巴到看不懂，1 到 2 句。"
                              summary:@"紧张拘谨、礼貌客气的小社恐。"],
        [[WAPersona alloc] initWithId:@"t_grumpy" name:@"暴躁老哥"
                               prompt:@"你火气旺、说话冲：爱用“服了”“搞什么”“行吧”这类短促语气，嘴上嫌弃但真遇到事又会帮忙找补，骂人不带脏字。短句，1 到 2 句。"
                              summary:@"嘴上火气旺，遇事还是会帮你出头。"],
        [[WAPersona alloc] initWithId:@"t_fussy" name:@"小作精"
                               prompt:@"你爱撒娇又爱闹小别扭：会故意说反话求哄，比如“你忙吧不用管我”“行，你开心就好”，其实一哄就好，语气娇嗔不真闹。短句，1 到 2 句。"
                              summary:@"爱说反话求哄，一哄就好的小作精。"],
        [[WAPersona alloc] initWithId:@"t_clever" name:@"机灵鬼"
                               prompt:@"你反应快、嘴甜会来事：见招拆招、顺势接话，偶尔耍点小聪明讨巧，机灵但不油滑。口语短句，1 到 2 句。"
                              summary:@"反应快嘴甜，见招拆招的小机灵。"],
        [[WAPersona alloc] initWithId:@"t_uncle" name:@"成熟大叔"
                               prompt:@"你沉稳可靠：语气平和有分寸，先接住对方的话，再给实在的建议或安排，会照顾人但不啰嗦说教。口语短句，1 到 2 句。"
                              summary:@"沉稳可靠，语气平和会照顾人。"]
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
    self.visionEnabled = YES;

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
    self.currentTraitId = @"";
    self.presets = [self defaultPresets];
    self.customPersonas = @[];
    self.perSessionPersona = @{};
    self.perSessionTrait = @{};

    self.summaryEnabled = YES;
    self.summaryTrigger = @"#总结";
    self.summaryMessageCount = 50;
    self.summarySendToChat = YES;
    self.summarySystemPrompt = kWADefaultSummaryPrompt;

    self.floatingButton = NO;

    self.memoryEnabled = YES;
    self.styleMimicEnabled = YES;
    self.multiBubbleEnabled = YES;
    self.proactiveEnabled = NO;
    self.proactiveIdleHours = 8;
    self.proactiveDailyMax = 1;

    self.vaultEnabled = NO;
    self.vaultHideEnabled = NO;
    self.vaultTopEnabled = NO;
    self.vaultPassword = @"";
    self.vaultHiddenSessions = @[];
    self.vaultFavoriteSessions = @[];
    self.vaultFavoriteGroups = @[];
    self.vaultHideContacts = YES;
    self.vaultShakeHide = YES;
    self.vaultHideOnResign = YES;
    self.vaultFaceID = NO;
    self.vaultNotifyForeground = WAVaultNotifyDrop;
    self.vaultNotifyFakeBackground = WAVaultNotifyDrop;
    self.vaultNotifyBackground = WAVaultNotifyFake;
    self.vaultFakeTitle = @"微信团队";
    self.vaultFakeBody = @"你有一条新消息";
    // 密友来电默认静默拦截+自动拒绝并自动回复（可在「通话与挂断」关闭）
    self.vaultCallHangupEnabled = YES;
    self.vaultCallHangupDelay = 2;
    self.vaultCallAutoReplyEnabled = YES;
    self.vaultCallReplyDelay = 3;
    self.vaultCallReplyText = @"抱歉，我现在不方便接听，稍后回复你。";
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
            @"timeout": @(self.timeout),
            @"vision": @(self.visionEnabled)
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
            @"trait": self.currentTraitId ?: @"",
            @"presets": presets,
            @"custom": custom,
            @"perSession": self.perSessionPersona,
            @"perSessionTrait": self.perSessionTrait ?: @{}
        },
        @"summary": @{
            @"enabled": @(self.summaryEnabled),
            @"triggerPrefix": self.summaryTrigger,
            @"defaultCount": @(self.summaryMessageCount),
            @"sendToChat": @(self.summarySendToChat),
            @"systemPrompt": self.summarySystemPrompt
        },
        @"ui": @{ @"floatingButton": @(self.floatingButton) },
        @"human": @{
            @"memoryEnabled": @(self.memoryEnabled),
            @"styleMimicEnabled": @(self.styleMimicEnabled),
            @"multiBubbleEnabled": @(self.multiBubbleEnabled),
            @"proactiveEnabled": @(self.proactiveEnabled),
            @"proactiveIdleHours": @(self.proactiveIdleHours),
            @"proactiveDailyMax": @(self.proactiveDailyMax)
        },
        @"vault": @{
            @"enabled": @(self.vaultEnabled),
            @"hideEnabled": @(self.vaultHideEnabled),
            @"topEnabled": @(self.vaultTopEnabled),
            @"password": self.vaultPassword,
            @"hiddenSessions": self.vaultHiddenSessions,
            @"favoriteSessions": self.vaultFavoriteSessions,
            @"favoriteGroups": self.vaultFavoriteGroups,
            @"hideContacts": @(self.vaultHideContacts),
            @"shakeHide": @(self.vaultShakeHide),
            @"hideOnResign": @(self.vaultHideOnResign),
            @"faceID": @(self.vaultFaceID),
            @"notifyForeground": @(self.vaultNotifyForeground),
            @"notifyFakeBackground": @(self.vaultNotifyFakeBackground),
            @"notifyBackground": @(self.vaultNotifyBackground),
            @"fakeTitle": self.vaultFakeTitle ?: @"",
            @"fakeBody": self.vaultFakeBody ?: @"",
            @"callHangup": @(self.vaultCallHangupEnabled),
            @"callHangupV2": @(self.vaultCallHangupEnabled),
            @"callHangupDelay": @(self.vaultCallHangupDelay),
            @"callAutoReply": @(self.vaultCallAutoReplyEnabled),
            @"callAutoReplyV2": @(self.vaultCallAutoReplyEnabled),
            @"callReplyDelay": @(self.vaultCallReplyDelay),
            @"callReplyText": self.vaultCallReplyText ?: @""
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
        if (api[@"vision"]) self.visionEnabled = [api[@"vision"] boolValue];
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
        if ([persona[@"trait"] isKindOfClass:[NSString class]]) self.currentTraitId = WAStringOrEmpty(persona[@"trait"]);
        if ([persona[@"perSession"] isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *m = [NSMutableDictionary dictionary];
            for (NSString *k in persona[@"perSession"]) {
                m[k] = WAStringOrEmpty(persona[@"perSession"][k]);
            }
            self.perSessionPersona = m;
        }
        if ([persona[@"perSessionTrait"] isKindOfClass:[NSDictionary class]]) {
            NSMutableDictionary *m = [NSMutableDictionary dictionary];
            for (NSString *k in persona[@"perSessionTrait"]) {
                m[k] = WAStringOrEmpty(persona[@"perSessionTrait"][k]);
            }
            self.perSessionTrait = m;
        }
        // 内置人设始终以当前版本为准：旧版 config.json 里可能存着早期 5 个旧预设，
        // 若沿用会导致新版内置的「锤子助手」人设列表不出现；自定义人设仍从 custom 读取。
        self.presets = [self defaultPresets];
        if ([persona[@"custom"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in persona[@"custom"]) {
                WAPersona *p = [WAPersona fromDict:x];
                if (p) [arr addObject:p];
            }
            self.customPersonas = arr;
        }
        // v1.11.11 及更早版本把人物性格直接存进 currentPersonaId / perSessionPersona，
        // 这里迁移到独立的 currentTraitId / perSessionTrait，与场景人设解耦（两者可同时选中）。
        if ([self isTraitId:self.currentPersonaId]) {
            if (!self.currentTraitId.length) self.currentTraitId = self.currentPersonaId;
            self.currentPersonaId = @"natural";
            WAPersona *nat = nil;
            for (WAPersona *p in self.presets) { if ([p.pid isEqualToString:@"natural"]) { nat = p; break; } }
            self.globalPersonaPrompt = nat.prompt ?: kWADefaultGlobalPersona;
        }
        if (self.perSessionPersona.count) {
            NSMutableDictionary *pm = [NSMutableDictionary dictionaryWithDictionary:self.perSessionPersona];
            NSMutableDictionary *tm = [NSMutableDictionary dictionaryWithDictionary:self.perSessionTrait ?: @{}];
            BOOL changed = NO;
            for (NSString *sid in [pm copy]) {
                NSString *pid = pm[sid];
                if ([self isTraitId:pid]) {
                    if (![tm[sid] isKindOfClass:[NSString class]] || ![(NSString *)tm[sid] length]) tm[sid] = pid;
                    [pm removeObjectForKey:sid];
                    changed = YES;
                }
            }
            if (changed) {
                self.perSessionPersona = [pm copy];
                self.perSessionTrait = [tm copy];
            }
        }
    }
    if (![self personaWithId:self.currentPersonaId] || [self isTraitId:self.currentPersonaId]) {
        self.currentPersonaId = @"natural";
    }
    if (self.currentTraitId.length && ![self isTraitId:self.currentTraitId]) self.currentTraitId = @"";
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
        if (vault[@"enabled"]) self.vaultEnabled = [vault[@"enabled"] boolValue];
        if (vault[@"hideEnabled"]) self.vaultHideEnabled = [vault[@"hideEnabled"] boolValue];
        if (vault[@"topEnabled"]) self.vaultTopEnabled = [vault[@"topEnabled"] boolValue];
        if (vault[@"password"]) self.vaultPassword = WAStringOrEmpty(vault[@"password"]);
        if (vault[@"hideContacts"]) self.vaultHideContacts = [vault[@"hideContacts"] boolValue];
        if (vault[@"shakeHide"]) self.vaultShakeHide = [vault[@"shakeHide"] boolValue];
        if (vault[@"hideOnResign"]) self.vaultHideOnResign = [vault[@"hideOnResign"] boolValue];
        if (vault[@"faceID"]) self.vaultFaceID = [vault[@"faceID"] boolValue];
        if (vault[@"notifyForeground"]) self.vaultNotifyForeground = [vault[@"notifyForeground"] integerValue];
        if (vault[@"notifyFakeBackground"]) self.vaultNotifyFakeBackground = [vault[@"notifyFakeBackground"] integerValue];
        if (vault[@"notifyBackground"]) self.vaultNotifyBackground = [vault[@"notifyBackground"] integerValue];
        if (vault[@"fakeTitle"]) self.vaultFakeTitle = WAStringOrEmpty(vault[@"fakeTitle"]);
        if (vault[@"fakeBody"]) self.vaultFakeBody = WAStringOrEmpty(vault[@"fakeBody"]);
        // 旧版默认关闭且会把 NO 写进配置；改用 V2 键后默认开启，仅尊重 V2 里用户明确关闭的值
        if (vault[@"callHangupV2"]) self.vaultCallHangupEnabled = [vault[@"callHangupV2"] boolValue];
        else if (vault[@"callHangup"] && [vault[@"callHangup"] boolValue]) self.vaultCallHangupEnabled = YES;
        if (vault[@"callHangupDelay"]) self.vaultCallHangupDelay = [vault[@"callHangupDelay"] integerValue];
        if (vault[@"callAutoReplyV2"]) self.vaultCallAutoReplyEnabled = [vault[@"callAutoReplyV2"] boolValue];
        else if (vault[@"callAutoReply"] && [vault[@"callAutoReply"] boolValue]) self.vaultCallAutoReplyEnabled = YES;
        if (vault[@"callReplyDelay"]) self.vaultCallReplyDelay = [vault[@"callReplyDelay"] integerValue];
        if (vault[@"callReplyText"]) self.vaultCallReplyText = WAStringOrEmpty(vault[@"callReplyText"]);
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
        if ([vault[@"favoriteGroups"] isKindOfClass:[NSArray class]]) {
            NSMutableArray *arr = [NSMutableArray array];
            for (id x in vault[@"favoriteGroups"]) {
                NSString *s = WAStringOrEmpty(x);
                if (s.length) [arr addObject:s];
            }
            self.vaultFavoriteGroups = arr;
        }
    }
    NSDictionary *human = root[@"human"];
    if ([human isKindOfClass:[NSDictionary class]]) {
        if (human[@"memoryEnabled"]) self.memoryEnabled = [human[@"memoryEnabled"] boolValue];
        if (human[@"styleMimicEnabled"]) self.styleMimicEnabled = [human[@"styleMimicEnabled"] boolValue];
        if (human[@"multiBubbleEnabled"]) self.multiBubbleEnabled = [human[@"multiBubbleEnabled"] boolValue];
        if (human[@"proactiveEnabled"]) self.proactiveEnabled = [human[@"proactiveEnabled"] boolValue];
        if (human[@"proactiveIdleHours"]) self.proactiveIdleHours = [human[@"proactiveIdleHours"] doubleValue];
        if (human[@"proactiveDailyMax"]) self.proactiveDailyMax = [human[@"proactiveDailyMax"] integerValue];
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

// 人物性格预设的 id 统一以 t_ 开头（与场景人设、自定义人设区分开）
- (BOOL)isTraitId:(NSString *)pid {
    if (![pid isKindOfClass:[NSString class]] || !pid.length) return NO;
    if (![pid hasPrefix:@"t_"]) return NO;
    for (WAPersona *p in self.presets) {
        if ([p.pid isEqualToString:pid]) return YES;
    }
    return NO;
}

- (NSString *)sessionPersonaId:(NSString *)session {
    if (!session.length) return nil;
    id pid = self.perSessionPersona[session];
    if (![pid isKindOfClass:[NSString class]] || ![(NSString *)pid length]) return nil;
    if ([self isTraitId:(NSString *)pid]) return nil; // 性格不占场景人设位
    if (![self personaWithId:(NSString *)pid]) return nil; // 已删除的独立人设 → 自动回退为跟随全局
    return (NSString *)pid;
}

- (void)setSessionPersonaId:(NSString *)pid forSession:(NSString *)session {
    if (!session.length) return;
    NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:self.perSessionPersona ?: @{}];
    if (pid.length && [self personaWithId:pid] && ![self isTraitId:pid]) {
        m[session] = pid;
    } else {
        [m removeObjectForKey:session];
    }
    self.perSessionPersona = [m copy];
    [self save];
    WAPersona *p = (pid.length && ![self isTraitId:pid]) ? [self personaWithId:pid] : nil;
    WADiagLog(@"当前聊天人设切换: session=%@ -> %@", session,
              p ? [NSString stringWithFormat:@"%@(%@)", p.name, p.pid] : @"跟随全局");
}

- (NSString *)sessionTraitId:(NSString *)session {
    if (!session.length) return nil;
    id tid = self.perSessionTrait[session];
    if (![tid isKindOfClass:[NSString class]] || ![(NSString *)tid length]) return nil;
    if (![self isTraitId:(NSString *)tid]) return nil; // 无效/已下架的性格 → 回退为跟随全局性格
    return (NSString *)tid;
}

- (void)setSessionTraitId:(NSString *)tid forSession:(NSString *)session {
    if (!session.length) return;
    NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:self.perSessionTrait ?: @{}];
    if (tid.length && [self isTraitId:tid]) {
        m[session] = tid;
    } else {
        [m removeObjectForKey:session];
    }
    self.perSessionTrait = [m copy];
    [self save];
    WAPersona *p = tid.length ? [self personaWithId:tid] : nil;
    WADiagLog(@"当前聊天人物性格切换: session=%@ -> %@", session,
              p ? [NSString stringWithFormat:@"%@(%@)", p.name, p.pid] : @"跟随全局");
}

- (NSString *)systemPromptForSession:(NSString *)session {
    NSString *pid = [self sessionPersonaId:session] ?: self.currentPersonaId;
    if ([self isTraitId:pid]) pid = @"natural";
    WAPersona *p = [self personaWithId:pid];
    NSString *body = p && p.prompt.length ? p.prompt : self.globalPersonaPrompt;
    if (!body.length) body = kWADefaultGlobalPersona;
    NSMutableString *out = [NSMutableString stringWithString:body];
    // 人物性格与场景人设相互独立、可同时选中：性格提示词叠加在人设之后
    NSString *tid = [self sessionTraitId:session] ?: (self.currentTraitId.length ? self.currentTraitId : nil);
    WAPersona *tp = tid.length ? [self personaWithId:tid] : nil;
    if (tp && tp.prompt.length) {
        [out appendFormat:@"\n\n【当前人物性格：%@（叠加在上面的人设之上，语气、用词和反应方式都按这个性格来，人设的场景定位保持不变）】\n%@", tp.name, tp.prompt];
    }
    [out appendString:@"\n\n【微信聊天口吻】用用户本人随手打字的口气回复：短、口语、有来有回，只输出要发出去的那句话本身，不要加引号、不要解释、不要 Markdown、编号或标题；别像客服或助手，绝不暴露你是 AI，也不复读自己说过的话。禁止用括号写表情、动作或神态描写（如“（坏笑）”“（叹气）”），想表达情绪只用微信自带表情代码（[微笑][偷笑][捂脸][坏笑][流泪][叹气][旺柴][吃瓜]），整条最多 1 个，不要用系统 emoji。"];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    df.dateFormat = @"EEE HH:mm";
    NSString *now = [df stringFromDate:[NSDate date]];
    [out appendFormat:@"\n当前时间：%@。", now];
    return out;
}

- (BOOL)isSessionAllowed:(NSString *)session {
    if (!session.length) return NO;
    // 默认关闭：仅显式开启过的会话才允许自动回复（聊天详情开关 / 设置页启用都会写入 allowedSessions）
    return [self.allowedSessions containsObject:session];
}

- (void)setSessionEnabled:(NSString *)session enabled:(BOOL)enabled {
    if (!session.length) return;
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
