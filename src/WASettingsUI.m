#import "WASettingsUI.h"
#import "WAConfig.h"
#import "WAHistory.h"
#import "WACore.h"
#import "WAAIClient.h"
#import "WASheetUI.h"
#import "WAFriendVault.h"
#import "WAFriendVaultUI.h"
#import "WAConceal.h"
#import "WAMemory.h"

static const NSInteger kWAFloatingTag = 22016;
static char kWASettingsInjectedKey;
static char kWASwitchKey;

static Class WAFindClassRespondingTo(SEL sel) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return Nil;
    Class *list = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(list, count);
    Class found = Nil;
    for (int i = 0; i < count; i++) {
        if (class_getClassMethod(list[i], sel)) { found = list[i]; break; }
    }
    free(list);
    return found;
}

static void WAOpenSettingsIMP(id self, SEL _cmd) {
    UIViewController *vc = [self isKindOfClass:[UIViewController class]] ? (UIViewController *)self : nil;
    [WASettingsUI openSettingsFromController:vc];
}

@implementation WASettingsUI

+ (void)injectEntryIntoSettingsController:(id)settingsVC {
    if (!settingsVC || ![settingsVC isKindOfClass:[UIViewController class]]) return;
    if (objc_getAssociatedObject(settingsVC, &kWASettingsInjectedKey)) return;
    objc_setAssociatedObject(settingsVC, &kWASettingsInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    Class cls = [settingsVC class];
    SEL openSel = @selector(waOpenAIAssistant);
    if (!class_getInstanceMethod(cls, openSel)) {
        class_addMethod(cls, openSel, (IMP)WAOpenSettingsIMP, "v@:");
    }

    BOOL inserted = NO;
    @try {
        id tableViewInfo = [settingsVC valueForKey:@"m_tableViewInfo"];
        if (tableViewInfo && [tableViewInfo respondsToSelector:@selector(insertSection:At:)]) {
            SEL secSel = @selector(sectionInfoDefaut);
            Class secCls = WAFindClassRespondingTo(secSel);
            if (!secCls) {
                secSel = @selector(sectionInfoHeader:);
                secCls = WAFindClassRespondingTo(secSel);
            }
            SEL cellSel = @selector(normalCellForSel:target:title:accessoryType:);
            Class cellCls = WAFindClassRespondingTo(cellSel);
            if (secCls && cellCls) {
                id section = (secSel == @selector(sectionInfoDefaut)) ?
                    ((id (*)(id, SEL))objc_msgSend)(secCls, secSel) :
                    ((id (*)(id, SEL, id))objc_msgSend)(secCls, secSel, @"AI 助手");
                id cell = ((id (*)(id, SEL, SEL, id, NSString *, NSInteger))objc_msgSend)
                    (cellCls, cellSel, openSel, settingsVC, @"AI 助手", 1);
                if (section && cell && [section respondsToSelector:@selector(addCell:)]) {
                    [section performSelector:@selector(addCell:) withObject:cell];
                    ((void (*)(id, SEL, id, NSUInteger))objc_msgSend)(tableViewInfo, @selector(insertSection:At:), section, 0);
                    id tableView = [tableViewInfo respondsToSelector:@selector(getTableView)] ? [tableViewInfo performSelector:@selector(getTableView)] : nil;
                    if ([tableView respondsToSelector:@selector(reloadData)]) [tableView performSelector:@selector(reloadData)];
                    inserted = YES;
                    WA_LOG(@"已在设置页插入 AI 助手入口");
                }
            }
        }
    } @catch (NSException *e) {
        WA_LOG(@"设置页表格注入失败，改用导航栏入口: %@", e.reason);
    }

    if (!inserted && [settingsVC isKindOfClass:[UIViewController class]]) {
        UIViewController *vc = (UIViewController *)settingsVC;
        UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:@"AI 助手"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:vc action:openSel];
        vc.navigationItem.rightBarButtonItem = item;
        WA_LOG(@"已添加导航栏 AI 助手入口");
    }
}

+ (void)showFloatingButtonIfNeeded {
    UIWindow *win = UIApplication.sharedApplication.keyWindow;
    if (!win || [win viewWithTag:kWAFloatingTag]) return;
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
    btn.tag = kWAFloatingTag;
    btn.frame = CGRectMake(win.bounds.size.width - 62, win.bounds.size.height - 150, 44, 44);
    btn.backgroundColor = [[UIColor alloc] initWithRed:0.15 green:0.45 blue:0.92 alpha:0.88];
    btn.layer.cornerRadius = 22;
    btn.clipsToBounds = YES;
    [btn setTitle:@"AI" forState:UIControlStateNormal];
    [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [btn.titleLabel setFont:[UIFont boldSystemFontOfSize:15]];
    [btn addTarget:self action:@selector(floatingTapped:) forControlEvents:UIControlEventTouchUpInside];
    [win addSubview:btn];
}

+ (void)floatingTapped:(UIButton *)btn {
    [self openSettingsFromController:UIApplication.sharedApplication.keyWindow.rootViewController];
}

+ (void)openSettingsFromController:(UIViewController *)vc {
    if (!vc) vc = UIApplication.sharedApplication.keyWindow.rootViewController;
    if (!vc) return;
    UIViewController *presenting = vc.presentedViewController ?: vc;
    if ([presenting isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)presenting;
        if ([nav.topViewController isKindOfClass:NSClassFromString(@"WASettingsViewController")]) return;
    }
    Class cls = NSClassFromString(@"WASettingsViewController");
    if (!cls) return;
    UIViewController *settings = [[cls alloc] init];
    settings.title = @"AI 助手";
    settings.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
                                                                                             target:settings
                                                                                             action:@selector(waCloseSettings)];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:settings];
    // 全屏 + 不透明导航栏：避免旧版 sheet 下内容与导航标题重叠
    nav.modalPresentationStyle = UIModalPresentationFullScreen;
    UINavigationBarAppearance *ap = [[UINavigationBarAppearance alloc] init];
    [ap configureWithDefaultBackground];
    nav.navigationBar.standardAppearance = ap;
    nav.navigationBar.scrollEdgeAppearance = ap;
    nav.navigationBar.compactAppearance = ap;
    nav.navigationBar.translucent = NO;
    [presenting presentViewController:nav animated:!UIAccessibilityIsReduceMotionEnabled() completion:nil];
}

@end

#pragma mark - 设置页

@interface WASettingsViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSArray<NSString *> *sectionFooters;
@property (nonatomic, strong) UILabel *headerStatusLabel;
@end

@implementation WASettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AI 助手";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentAlways;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);

    [self buildModel];
    [self buildHeader];
    [self.tableView reloadData];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh)
                                                 name:UIApplicationWillEnterForegroundNotification object:nil];
}

- (void)buildHeader {
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 320, 104)];
    UILabel *title = [[UILabel alloc] init];
    title.text = @"WeChatAI";
    title.font = [UIFont systemFontOfSize:28 weight:UIFontWeightBold];
    title.textColor = [UIColor labelColor];
    title.translatesAutoresizingMaskIntoConstraints = NO;
    self.headerStatusLabel = [[UILabel alloc] init];
    self.headerStatusLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    self.headerStatusLabel.textColor = [UIColor secondaryLabelColor];
    self.headerStatusLabel.numberOfLines = 0;
    self.headerStatusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    UILabel *sub = [[UILabel alloc] init];
    sub.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    sub.textColor = [UIColor tertiaryLabelColor];
    sub.text = @"在聊天页点右上角 AI 按钮（变绿）即可为该会话开启自动回复";
    sub.numberOfLines = 0;
    sub.translatesAutoresizingMaskIntoConstraints = NO;
    [header addSubview:title];
    [header addSubview:self.headerStatusLabel];
    [header addSubview:sub];
    [NSLayoutConstraint activateConstraints:@[
        [title.topAnchor constraintEqualToAnchor:header.topAnchor constant:8],
        [title.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:20],
        [self.headerStatusLabel.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:4],
        [self.headerStatusLabel.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [self.headerStatusLabel.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-20],
        [sub.topAnchor constraintEqualToAnchor:self.headerStatusLabel.bottomAnchor constant:2],
        [sub.leadingAnchor constraintEqualToAnchor:title.leadingAnchor],
        [sub.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-20],
        [sub.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-8]
    ]];
    CGSize size = [header systemLayoutSizeFittingSize:CGSizeMake(self.tableView.bounds.size.width, 0)
                        withHorizontalFittingPriority:UILayoutPriorityRequired
                              verticalFittingPriority:UILayoutPriorityFittingSizeLevel];
    header.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, MAX(96, size.height));
    self.tableView.tableHeaderView = header;
    [self updateHeader];
}

- (void)updateHeader {
    WAConfig *c = WAConfig.shared;
    if (!c.enabled) {
        self.headerStatusLabel.text = @"已停用 · 在下方打开「启用插件」";
        self.headerStatusLabel.textColor = [UIColor secondaryLabelColor];
    } else {
        NSString *pname = [c personaWithId:c.currentPersonaId].name ?: @"自然好友";
        WAPersona *tp = c.currentTraitId.length ? [c personaWithId:c.currentTraitId] : nil;
        if (tp) pname = [NSString stringWithFormat:@"%@ + %@", pname, tp.name];
        self.headerStatusLabel.text = [NSString stringWithFormat:@"运行中 · 已开启 %lu 个会话 · 人设：%@",
                                       (unsigned long)c.allowedSessions.count, pname];
        self.headerStatusLabel.textColor = [UIColor systemGreenColor];
    }
}

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title {
    return @{@"k": key, @"type": type, @"t": title};
}

- (void)buildModel {
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithArray:@[@"模型与接口", @"自动回复", @"人设", @"记忆与拟人", @"主动聊天", @"上下文与总结", @"工具"]];
    NSMutableArray<NSString *> *footers = [NSMutableArray arrayWithArray:@[
        @"支持 OpenAI 兼容接口（DeepSeek、中转站、自建服务等）。Key 仅保存在本机 WeChatAI/config.json。",
        @"自动回复默认关闭：先在聊天页右上角点 AI 按钮（或聊天详情开关）逐个会话开启。提示：在「文件传输助手」里开启后，你发给自己的消息也会被当作对方消息来测试。",
        @"人设决定说话风格；配合「模仿我的说话风格」会更贴近你本人的口吻。\n单个聊天可在聊天页右上角 AI 按钮 →「当前聊天设置 → 当前人设」里独立选择人设，不影响其他会话。\n说话风格画像、学习风格、查看/清空当前会话记忆等只针对单个聊天的设置，也都在「当前聊天设置」里。",
        @"开启长期记忆后，AI 会记住对方的关键信息；每 3 轮自动更新一次。",
        @"仅在微信前台且处于 8:00–23:00 时检查；距上次聊天超过设定时长才主动发一句，每会话每日有上限。",
        @"控制 AI 理解上下文所需的历史消息与聊天总结。\n立即总结、查看已记录条数、清空聊天记录等当前聊天专属操作，请点聊天页右上角 AI 按钮进入「当前聊天设置」。",
        @"全局工具与诊断信息。"
    ]];
    NSMutableArray<NSArray<NSDictionary *> *> *sections = [NSMutableArray arrayWithArray:@[
        @[
            [self row:@"enable" type:@"sw" title:@"启用插件"],
            [self row:@"baseURL" type:@"val" title:@"API 地址"],
            [self row:@"apiKey" type:@"val" title:@"API Key"],
            [self row:@"model" type:@"val" title:@"模型名称"],
            [self row:@"temperature" type:@"val" title:@"温度"],
            [self row:@"maxTokens" type:@"val" title:@"最大 Token"],
            [self row:@"timeout" type:@"val" title:@"请求超时"],
            [self row:@"visionEnabled" type:@"sw" title:@"图片识图（图片消息发给多模态模型）"],
            [self row:@"testAPI" type:@"val" title:@"测试 API 连通性"]
        ],
        @[
            [self row:@"autoReply" type:@"sw" title:@"启用自动回复"],
            [self row:@"allowGroups" type:@"sw" title:@"允许群聊回复"],
            [self row:@"onlyMentioned" type:@"sw" title:@"群聊仅 @我 时回复"],
            [self row:@"delay" type:@"val" title:@"回复延迟"],
            [self row:@"dedupe" type:@"val" title:@"重复消息去重"],
            [self row:@"maxLen" type:@"val" title:@"回复最大长度"],
            [self row:@"scope" type:@"val" title:@"自动回复生效范围"],
            [self row:@"sessions" type:@"val" title:@"已开启 AI 的会话"],
            [self row:@"keywords" type:@"val" title:@"触发关键词"]
        ],
        @[
            [self row:@"persona" type:@"val" title:@"当前人设"],
            [self row:@"editPersona" type:@"val" title:@"编辑当前人设提示词"],
            [self row:@"addPersona" type:@"val" title:@"新增自定义人设"],
            [self row:@"managePersona" type:@"val" title:@"管理自定义人设"]
        ],
        @[
            [self row:@"memoryEnabled" type:@"sw" title:@"启用长期记忆"],
            [self row:@"styleMimicEnabled" type:@"sw" title:@"模仿我的说话风格"],
            [self row:@"multiBubbleEnabled" type:@"sw" title:@"长回复分行发送（多条气泡）"]
        ],
        @[
            [self row:@"proactiveEnabled" type:@"sw" title:@"主动发起话题"],
            [self row:@"proactiveIdleHours" type:@"val" title:@"多久没聊后主动发起"],
            [self row:@"proactiveDailyMax" type:@"val" title:@"每日最多主动次数"]
        ],
        @[
            [self row:@"historyMax" type:@"val" title:@"上下文历史条数"],
            [self row:@"loadHistory" type:@"sw" title:@"从微信补拉历史"],
            [self row:@"summaryEnabled" type:@"sw" title:@"启用聊天总结"],
            [self row:@"summaryTrigger" type:@"val" title:@"总结触发词"],
            [self row:@"summaryCount" type:@"val" title:@"总结条数"],
            [self row:@"summaryNoChat" type:@"sw" title:@"总结结果仅弹窗"],
            [self row:@"summaryPrompt" type:@"val" title:@"总结提示词"]
        ],
        @[
            [self row:@"exportConfig" type:@"val" title:@"导出配置 JSON"],
            [self row:@"reloadConfig" type:@"val" title:@"重新加载配置文件"],
            [self row:@"viewDiag" type:@"val" title:@"查看诊断日志"]
        ]
    ]];
    // 密友隐藏态下连同「密友与隐藏会话」整节隐藏，临时解锁后才恢复显示
    if (![WAConceal isConcealed]) {
        [titles addObject:@"密友与隐藏会话"];
        [footers addObject:@"密友：开启后密友/密群会话从首页隐藏；支持从好友列表、群聊列表多选，并设置解锁密码。"];
        [sections addObject:@[
            [self row:@"vaultPage" type:@"val" title:@"密友功能设置"]
        ]];
    }
    self.sectionTitles = [titles copy];
    self.sectionFooters = [footers copy];
    self.sections = [sections copy];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self buildModel];
    [self.tableView reloadData];
    [self updateHeader];
}

- (void)refresh {
    [self updateHeader];
    [self.tableView reloadData];
}

- (void)waCloseSettings {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)self.sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return (NSInteger)self.sections[(NSUInteger)section].count; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { return self.sectionTitles[(NSUInteger)section]; }
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section { return self.sectionFooters[(NSUInteger)section]; }

- (BOOL)switchValueForKey:(NSString *)k {
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"enable"]) return c.enabled;
    if ([k isEqualToString:@"autoReply"]) return c.autoReplyEnabled;
    if ([k isEqualToString:@"allowGroups"]) return c.allowGroups;
    if ([k isEqualToString:@"onlyMentioned"]) return c.onlyWhenMentioned;
    if ([k isEqualToString:@"memoryEnabled"]) return c.memoryEnabled;
    if ([k isEqualToString:@"styleMimicEnabled"]) return c.styleMimicEnabled;
    if ([k isEqualToString:@"multiBubbleEnabled"]) return c.multiBubbleEnabled;
    if ([k isEqualToString:@"visionEnabled"]) return c.visionEnabled;
    if ([k isEqualToString:@"proactiveEnabled"]) return c.proactiveEnabled;
    if ([k isEqualToString:@"loadHistory"]) return c.loadHistoryFromWeChat;
    if ([k isEqualToString:@"summaryEnabled"]) return c.summaryEnabled;
    if ([k isEqualToString:@"summaryNoChat"]) return !c.summarySendToChat;
    if ([k isEqualToString:@"vaultHide"]) return c.vaultHideEnabled;
    if ([k isEqualToString:@"vaultTop"]) return c.vaultTopEnabled;
    return NO;
}

- (void)setSwitchValue:(BOOL)v forKey:(NSString *)k {
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"enable"]) c.enabled = v;
    else if ([k isEqualToString:@"autoReply"]) c.autoReplyEnabled = v;
    else if ([k isEqualToString:@"allowGroups"]) c.allowGroups = v;
    else if ([k isEqualToString:@"onlyMentioned"]) c.onlyWhenMentioned = v;
    else if ([k isEqualToString:@"memoryEnabled"]) c.memoryEnabled = v;
    else if ([k isEqualToString:@"styleMimicEnabled"]) c.styleMimicEnabled = v;
    else if ([k isEqualToString:@"multiBubbleEnabled"]) c.multiBubbleEnabled = v;
    else if ([k isEqualToString:@"visionEnabled"]) c.visionEnabled = v;
    else if ([k isEqualToString:@"proactiveEnabled"]) c.proactiveEnabled = v;
    else if ([k isEqualToString:@"loadHistory"]) c.loadHistoryFromWeChat = v;
    else if ([k isEqualToString:@"summaryEnabled"]) c.summaryEnabled = v;
    else if ([k isEqualToString:@"summaryNoChat"]) c.summarySendToChat = !v;
    else if ([k isEqualToString:@"vaultHide"]) {
        c.vaultHideEnabled = v;
        if (v) dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
    } else if ([k isEqualToString:@"vaultTop"]) {
        c.vaultTopEnabled = v;
        if (v) dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault clearFavoriteTop]; [WAFriendVault refreshMainSessionList]; });
    }
    [c save];
    WADiagLog(@"设置页开关变更: %@ = %d", k, v);
    [self updateHeader];
}

- (void)switchChanged:(UISwitch *)sw {
    NSString *k = objc_getAssociatedObject(sw, &kWASwitchKey);
    if (!k.length) return;
    [self setSwitchValue:sw.isOn forKey:k];
}

- (NSString *)valueForRow:(NSDictionary *)row {
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"baseURL"]) return c.baseURL;
    if ([k isEqualToString:@"apiKey"]) return c.apiKey.length ? @"已填写" : @"未填写";
    if ([k isEqualToString:@"model"]) return c.model;
    if ([k isEqualToString:@"temperature"]) return [NSString stringWithFormat:@"%.2f", c.temperature];
    if ([k isEqualToString:@"maxTokens"]) return [NSString stringWithFormat:@"%ld", (long)c.maxTokens];
    if ([k isEqualToString:@"timeout"]) return [NSString stringWithFormat:@"%.0f 秒", c.timeout];
    if ([k isEqualToString:@"testAPI"]) return @"点击测试";
    if ([k isEqualToString:@"delay"]) return [NSString stringWithFormat:@"%.1f 秒", c.replyDelaySeconds];
    if ([k isEqualToString:@"dedupe"]) return [NSString stringWithFormat:@"%.0f 秒", MAX(c.cooldownSeconds, 15.0)];
    if ([k isEqualToString:@"maxLen"]) return [NSString stringWithFormat:@"%ld 字", (long)c.replyMaxLength];
    if ([k isEqualToString:@"scope"]) return @"按会话开关（默认关）";
    if ([k isEqualToString:@"sessions"]) return [NSString stringWithFormat:@"%lu 个会话", (unsigned long)c.allowedSessions.count];
    if ([k isEqualToString:@"keywords"]) return c.keywords.count ? [c.keywords componentsJoinedByString:@"、"] : @"全部消息";
    if ([k isEqualToString:@"persona"]) {
        NSString *name = [c personaWithId:c.currentPersonaId].name ?: @"自然好友";
        WAPersona *tp = c.currentTraitId.length ? [c personaWithId:c.currentTraitId] : nil;
        return tp ? [NSString stringWithFormat:@"%@ + %@", name, tp.name] : name;
    }
    if ([k isEqualToString:@"managePersona"]) return [NSString stringWithFormat:@"%lu 个", (unsigned long)c.customPersonas.count];
    if ([k isEqualToString:@"styleProfile"]) return [[WAMemory shared] styleForSession:WAFindCurrentChatSession()].length ? @"已学习" : @"未学习";
    if ([k isEqualToString:@"viewMemory"]) return [[WAMemory shared] memoryForSession:WAFindCurrentChatSession()].length ? @"查看" : @"暂无";
    if ([k isEqualToString:@"proactiveIdleHours"]) return [NSString stringWithFormat:@"%.0f 小时", c.proactiveIdleHours];
    if ([k isEqualToString:@"proactiveDailyMax"]) return [NSString stringWithFormat:@"%ld 次", (long)c.proactiveDailyMax];
    if ([k isEqualToString:@"triggerProactive"]) return @"测试";
    if ([k isEqualToString:@"historyMax"]) return [NSString stringWithFormat:@"%ld 条", (long)c.historyMaxMessages];
    if ([k isEqualToString:@"summaryTrigger"]) return c.summaryTrigger;
    if ([k isEqualToString:@"summaryCount"]) return [NSString stringWithFormat:@"%ld 条", (long)c.summaryMessageCount];
    if ([k isEqualToString:@"vaultPage"]) {
        if (!c.vaultEnabled) {
            return (c.vaultFavoriteSessions.count || c.vaultFavoriteGroups.count) ?
                [NSString stringWithFormat:@"未开启 · 密友 %lu 位", (unsigned long)(c.vaultFavoriteSessions.count + c.vaultFavoriteGroups.count)] : @"未开启";
        }
        return [NSString stringWithFormat:@"已开启 · 密友 %lu 位 · 密群 %lu 个",
                (unsigned long)c.vaultFavoriteSessions.count, (unsigned long)c.vaultFavoriteGroups.count];
    }
    if ([k isEqualToString:@"vaultFav"]) return [NSString stringWithFormat:@"%lu 个", (unsigned long)c.vaultFavoriteSessions.count];
    if ([k isEqualToString:@"vaultHidden"]) return [NSString stringWithFormat:@"%lu 个", (unsigned long)c.vaultHiddenSessions.count];
    if ([k isEqualToString:@"vaultPwd"]) return c.vaultPassword.length ? @"已设置" : @"未设置";
    return @"";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    NSString *type = row[@"type"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    cell.textLabel.text = row[@"t"];
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    cell.textLabel.textColor = [UIColor labelColor];
    if ([type isEqualToString:@"sw"]) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [self switchValueForKey:k];
        sw.onTintColor = [UIColor systemGreenColor];
        objc_setAssociatedObject(sw, &kWASwitchKey, k, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        NSString *v = [self valueForRow:row];
        BOOL accent = ([v isEqualToString:@"点击测试"] || [v isEqualToString:@"测试"]);
        if (@available(iOS 14.0, *)) {
            UIListContentConfiguration *content = [UIListContentConfiguration cellConfiguration];
            content.text = row[@"t"];
            content.textProperties.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
            content.textProperties.color = [UIColor labelColor];
            content.secondaryText = v.length ? v : nil;
            content.secondaryTextProperties.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
            content.secondaryTextProperties.color = accent ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
            [cell setContentConfiguration:content];
        } else {
            cell.detailTextLabel.text = v.length ? v : nil;
            cell.detailTextLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightRegular];
            cell.detailTextLabel.textColor = accent ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
        }
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}

- (void)alertTitle:(NSString *)title message:(NSString *)message {
    WASheetAction *ok = [[WASheetAction alloc] initWithTitle:@"好" primary:YES handler:nil];
    [WASheetUI presentFrom:self title:title message:message textValue:nil secure:NO placeholder:nil actions:@[ok]];
}

- (void)editTextTitle:(NSString *)title initial:(NSString *)initial placeholder:(NSString *)ph secure:(BOOL)secure save:(void (^)(NSString *))save {
    [self editTextTitle:title message:nil initial:initial placeholder:ph secure:secure save:save];
}

- (void)editTextTitle:(NSString *)title message:(NSString *)message initial:(NSString *)initial placeholder:(NSString *)ph save:(void (^)(NSString *))save {
    [self editTextTitle:title message:message initial:initial placeholder:ph secure:NO save:save];
}

- (void)editTextTitle:(NSString *)title message:(NSString *)message initial:(NSString *)initial placeholder:(NSString *)ph secure:(BOOL)secure save:(void (^)(NSString *))save {
    __weak typeof(self) weakSelf = self;
    [WASheetUI presentEditorFrom:self title:title message:message initialText:initial placeholder:ph secure:secure onSave:^(NSString *text) {
        if (save) save(text ?: @"");
        [WAConfig.shared save];
        [weakSelf refresh];
    }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    if ([row[@"type"] isEqualToString:@"sw"]) return;
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    __weak typeof(self) weakSelf = self;
    NSString *cur = WAFindCurrentChatSession();

    if ([k isEqualToString:@"vaultPage"]) {
        WAFriendVaultViewController *vc = [[WAFriendVaultViewController alloc] init];
        vc.title = @"密友功能设置";
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }
    if ([k isEqualToString:@"baseURL"]) { [self editTextTitle:@"API 地址" initial:c.baseURL placeholder:@"https://api.deepseek.com/v1" secure:NO save:^(NSString *t){ c.baseURL = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }]; return; }
    if ([k isEqualToString:@"apiKey"]) { [self editTextTitle:@"API Key" initial:c.apiKey placeholder:@"sk-..." secure:YES save:^(NSString *t){ c.apiKey = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }]; return; }
    if ([k isEqualToString:@"model"]) { [self editTextTitle:@"模型名称" initial:c.model placeholder:@"deepseek-chat" secure:NO save:^(NSString *t){ c.model = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]; }]; return; }
    if ([k isEqualToString:@"temperature"]) { [self editTextTitle:@"温度 (0~2)" initial:[NSString stringWithFormat:@"%.2f", c.temperature] placeholder:@"0.7" secure:NO save:^(NSString *t){ c.temperature = MIN(MAX([t doubleValue], 0), 2); }]; return; }
    if ([k isEqualToString:@"maxTokens"]) { [self editTextTitle:@"最大 Token" initial:[NSString stringWithFormat:@"%ld", (long)c.maxTokens] placeholder:@"512" secure:NO save:^(NSString *t){ c.maxTokens = (NSInteger)MAX(64, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"timeout"]) { [self editTextTitle:@"请求超时（秒）" initial:[NSString stringWithFormat:@"%.0f", c.timeout] placeholder:@"45" secure:NO save:^(NSString *t){ c.timeout = MAX(10, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"testAPI"]) {
        WASheetAction *close = [[WASheetAction alloc] initWithTitle:@"关闭" primary:NO handler:nil];
        WAFluidSheetViewController *sheet = [[WAFluidSheetViewController alloc] initWithTitle:@"API 连通测试"
            message:@"正在向当前接口发送测试请求…" textValue:nil secure:NO placeholder:nil actions:@[close]];
        [self presentViewController:sheet animated:YES completion:nil];
        if (@available(iOS 16.0, *)) {
            sheet.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:nil resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return 280; }]];
            sheet.sheetPresentationController.prefersGrabberVisible = YES;
            sheet.sheetPresentationController.preferredCornerRadius = 24;
        }
        [[WAAIClient shared] testConnectionWithCompletion:^(BOOL ok, NSString *message) {
            dispatch_async(dispatch_get_main_queue(), ^{
                sheet.title = ok ? @"连通成功" : @"连通失败";
                sheet.messageLabel.text = message;
            });
        }];
        return;
    }
    if ([k isEqualToString:@"delay"]) { [self editTextTitle:@"回复延迟（秒）" initial:[NSString stringWithFormat:@"%.1f", c.replyDelaySeconds] placeholder:@"1.5" secure:NO save:^(NSString *t){ c.replyDelaySeconds = MAX(0, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"dedupe"]) { [self editTextTitle:@"重复消息去重（秒）" initial:[NSString stringWithFormat:@"%.0f", MAX(c.cooldownSeconds, 15.0)] placeholder:@"15" secure:NO save:^(NSString *t){ c.cooldownSeconds = MAX(15, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"maxLen"]) { [self editTextTitle:@"回复最大长度（字）" initial:[NSString stringWithFormat:@"%ld", (long)c.replyMaxLength] placeholder:@"500" secure:NO save:^(NSString *t){ c.replyMaxLength = (NSInteger)MAX(0, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"scope"]) { [self alertTitle:@"自动回复生效范围" message:@"默认全部会话关闭。请在聊天页右上角点击 AI 按钮开启该会话（变绿），或在聊天详情打开「启用 AI 助手」。"]; return; }
    if ([k isEqualToString:@"sessions"]) {
        [self editTextTitle:@"已开启 AI 的会话" message:@"每行一个 wxid_xxx 或 群id@chatroom" initial:[c.allowedSessions componentsJoinedByString:@"\n"] placeholder:@"wxid_xxx\n12345@chatroom" save:^(NSString *t){
            NSMutableArray *arr = [NSMutableArray array];
            for (NSString *line in [t componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                NSString *s = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (s.length) [arr addObject:s];
            }
            c.allowedSessions = arr;
        }]; return;
    }
    if ([k isEqualToString:@"keywords"]) { [self editTextTitle:@"触发关键词" message:@"逗号分隔，留空表示所有消息都触发" initial:[c.keywords componentsJoinedByString:@","] placeholder:@"留空=全部消息" secure:NO save:^(NSString *t){
        NSMutableArray *arr = [NSMutableArray array];
        for (NSString *x in [t componentsSeparatedByString:@","]) {
            NSString *s = [x stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (s.length) [arr addObject:s];
        }
        c.keywords = arr;
    }]; return; }
    if ([k isEqualToString:@"persona"] || [k isEqualToString:@"managePersona"]) {
        Class pickerCls = NSClassFromString(@"WAPersonaPickerViewController");
        if (pickerCls) {
            UIViewController *p = [[pickerCls alloc] init];
            [self.navigationController pushViewController:p animated:YES];
        }
        return;
    }
    if ([k isEqualToString:@"editPersona"]) {
        WAPersona *p = [c personaWithId:c.currentPersonaId];
        [self editTextTitle:[NSString stringWithFormat:@"%@ · 人设提示词", p.name ?: @"当前"] message:@"描述 AI 的角色、语气和回复习惯" initial:c.globalPersonaPrompt placeholder:@"例如：你是我的专属嘴替……" save:^(NSString *t){ c.globalPersonaPrompt = t; }];
        return;
    }
    if ([k isEqualToString:@"addPersona"]) {
        UIAlertController *al = [UIAlertController alertControllerWithTitle:@"新增自定义人设" message:nil preferredStyle:UIAlertControllerStyleAlert];
        [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"名称（如：搞笑达人）"; }];
        [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"提示词（描述说话风格）"; }];
        [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [al addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            NSString *name = [al.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            NSString *prompt = [al.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!name.length || !prompt.length) return;
            NSString *pid = [NSString stringWithFormat:@"custom_%ld", (long)(time(NULL) % 1000000)];
            WAPersona *np = [[WAPersona alloc] initWithId:pid name:name prompt:prompt summary:@"自定义人设"];
            NSMutableArray *arr = [NSMutableArray arrayWithArray:c.customPersonas];
            [arr addObject:np];
            c.customPersonas = arr;
            c.currentPersonaId = pid;
            c.globalPersonaPrompt = prompt;
            [c save];
            [weakSelf refresh];
        }]];
        [self presentViewController:al animated:YES completion:nil];
        return;
    }
    if ([k isEqualToString:@"styleProfile"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        NSString *style = [[WAMemory shared] styleForSession:cur];
        [self editTextTitle:@"我的说话风格画像" message:@"由你本人在该会话中真实发送的消息学习得到，可手动修改" initial:style placeholder:@"尚未学习，点下方“学习我的说话风格”" secure:NO save:^(NSString *t){ [[WAMemory shared] setStyle:t forSession:cur]; }];
        return;
    }
    if ([k isEqualToString:@"learnStyle"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        void (^doLearn)(void) = ^{
            [[WAMemory shared] learnStyleForSession:cur completion:^(NSString *style, NSInteger n) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (style.length) [weakSelf alertTitle:@"学习完成" message:[NSString stringWithFormat:@"已从 %ld 条你本人的消息中学习到：\n%@", (long)n, style]];
                    else [weakSelf alertTitle:@"样本不足" message:[NSString stringWithFormat:@"只找到 %ld 条你本人发的消息（至少 5 条才能学习）。先在微信里多聊几句再试。", (long)n]];
                });
            }];
        };
        if (c.loadHistoryFromWeChat) {
            [WAHistory.shared loadFromWeChatForSession:cur limit:60 completion:^(NSInteger added) { doLearn(); }];
        } else doLearn();
        return;
    }
    if ([k isEqualToString:@"viewMemory"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        NSString *mem = [[WAMemory shared] memoryForSession:cur];
        [self alertTitle:@"当前会话长期记忆" message:mem.length ? mem : @"暂无记忆（聊天 3 轮后自动生成）"];
        return;
    }
    if ([k isEqualToString:@"clearMemory"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        [[WAMemory shared] clearForSession:cur];
        [self alertTitle:@"已清空" message:@"已清空当前会话的长期记忆与风格画像"];
        [self refresh];
        return;
    }
    if ([k isEqualToString:@"proactiveIdleHours"]) { [self editTextTitle:@"多久没聊后主动发起（小时）" initial:[NSString stringWithFormat:@"%.0f", c.proactiveIdleHours] placeholder:@"8" secure:NO save:^(NSString *t){ c.proactiveIdleHours = MAX(1, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"proactiveDailyMax"]) { [self editTextTitle:@"每日最多主动次数" initial:[NSString stringWithFormat:@"%ld", (long)c.proactiveDailyMax] placeholder:@"1" secure:NO save:^(NSString *t){ c.proactiveDailyMax = (NSInteger)MAX(1, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"triggerProactive"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        [[WACore shared] triggerProactiveForSession:cur];
        [self alertTitle:@"已触发" message:[NSString stringWithFormat:@"正在为当前聊天生成并发送一条主动消息…\n%@", cur]];
        return;
    }
    if ([k isEqualToString:@"historyMax"]) { [self editTextTitle:@"上下文历史条数" initial:[NSString stringWithFormat:@"%ld", (long)c.historyMaxMessages] placeholder:@"30" secure:NO save:^(NSString *t){ c.historyMaxMessages = (NSInteger)MAX(4, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"summaryTrigger"]) { [self editTextTitle:@"总结触发词" initial:c.summaryTrigger placeholder:@"#总结" secure:NO save:^(NSString *t){ c.summaryTrigger = t; }]; return; }
    if ([k isEqualToString:@"summaryCount"]) { [self editTextTitle:@"总结条数" initial:[NSString stringWithFormat:@"%ld", (long)c.summaryMessageCount] placeholder:@"50" secure:NO save:^(NSString *t){ c.summaryMessageCount = (NSInteger)MAX(5, [t doubleValue]); }]; return; }
    if ([k isEqualToString:@"summaryPrompt"]) { [self editTextTitle:@"总结提示词" message:@"群聊纪要的系统提示词" initial:c.summarySystemPrompt placeholder:@"你是群聊纪要助手…" save:^(NSString *t){ c.summarySystemPrompt = t; }]; return; }
    if ([k isEqualToString:@"addCurrent"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        [c setSessionEnabled:cur enabled:YES];
        [self alertTitle:@"已启用" message:[NSString stringWithFormat:@"已开启：%@", cur]];
        [self refresh];
        return;
    }
    if ([k isEqualToString:@"importHistory"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        NSArray<WAMessage *> *all = [WAHistory.shared recentMessagesForSession:cur limit:10000];
        NSArray<WAMessage *> *recent = [WAHistory.shared recentMessagesForSession:cur limit:c.historyMaxMessages];
        [self alertTitle:@"已记录的消息" message:[NSString stringWithFormat:@"当前会话插件已记录 %lu 条消息（每次回复会带最近 %lu 条作为上下文）。\n\n从插件运行起开始累计并持久保存，重启微信不丢失；更早的微信历史记录因宿主接口在 8.0.75 上会崩溃，暂不读取。", (unsigned long)all.count, (unsigned long)recent.count]];
        return;
    }
    if ([k isEqualToString:@"summarizeCurrent"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        [[WACore shared] triggerSummaryForSession:cur count:c.summaryMessageCount];
        [self.navigationController dismissViewControllerAnimated:YES completion:nil];
        return;
    }
    if ([k isEqualToString:@"clearCurrent"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        [WAHistory.shared clearSession:cur];
        [self alertTitle:@"已清空" message:@"已清空当前会话的插件缓存历史"];
        return;
    }
    if ([k isEqualToString:@"exportConfig"]) {
        NSError *err = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:[c toDict] options:NSJSONWritingPrettyPrinted error:&err];
        NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : err.localizedDescription;
        [UIPasteboard generalPasteboard].string = json ?: @"";
        [self alertTitle:@"已导出" message:@"配置 JSON 已复制到剪贴板"];
        return;
    }
    if ([k isEqualToString:@"reloadConfig"]) {
        [c load];
        [self refresh];
        [self alertTitle:@"已重新加载" message:@"配置文件已重新读取"];
        return;
    }
    if ([k isEqualToString:@"viewDiag"]) {
        [self alertTitle:@"诊断日志" message:WADiagReadTail()];
        return;
    }
    if ([k isEqualToString:@"vaultFav"] || [k isEqualToString:@"vaultHidden"]) {
        BOOL fav = [k isEqualToString:@"vaultFav"];
        NSArray *list = fav ? c.vaultFavoriteSessions : c.vaultHiddenSessions;
        NSString *title = fav ? @"密友会话列表" : @"隐藏会话列表";
        [self editTextTitle:title message:@"每行一个 wxid_xxx 或 群id@chatroom" initial:[list componentsJoinedByString:@"\n"] placeholder:@"wxid_xxx" secure:NO save:^(NSString *t){
            NSMutableArray *arr = [NSMutableArray array];
            for (NSString *line in [t componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                NSString *s = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
                if (s.length) [arr addObject:s];
            }
            if (fav) c.vaultFavoriteSessions = arr; else c.vaultHiddenSessions = arr;
            [c save];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (fav) [WAFriendVault clearFavoriteTop];
                [WAFriendVault refreshMainSessionList];
            });
        }];
        return;
    }
    if ([k isEqualToString:@"favCurrent"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        BOOL fav = ![c isSessionFavorite:cur];
        [c setSessionFavorite:cur favorite:fav];
        if (fav) {
            [c save];
            dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault clearFavoriteTop]; [WAFriendVault refreshMainSessionList]; });
        } else {
            [c save];
        }
        [self refresh];
        [self alertTitle:@"已更新" message:[NSString stringWithFormat:@"%@：%@", fav ? @"已将当前聊天加入密友" : @"已将当前聊天移出密友", cur]];
        return;
    }
    if ([k isEqualToString:@"hideCurrent"]) {
        if (!cur.length) { [self alertTitle:@"提示" message:@"还没有进入过聊天：请先点开任意聊天窗口，再回来操作（插件会记住最近打开的聊天）"]; return; }
        BOOL hide = ![c isSessionHidden:cur];
        [c setSessionHidden:cur hidden:hide];
        if (hide && !c.vaultHideEnabled) c.vaultHideEnabled = YES;
        [c save];
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
        [self refresh];
        [self alertTitle:@"已更新" message:[NSString stringWithFormat:@"%@：%@", hide ? @"已隐藏当前聊天（可在设置中恢复）" : @"已恢复当前聊天", cur]];
        return;
    }
    if ([k isEqualToString:@"restoreHidden"]) {
        [c clearHiddenSessions];
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
        [self refresh];
        [self alertTitle:@"已恢复" message:@"已恢复全部隐藏会话"];
        return;
    }
    if ([k isEqualToString:@"vaultPwd"]) {
        [self editTextTitle:@"隐藏管理密码（可选）" initial:c.vaultPassword placeholder:@"留空表示不设置" secure:YES save:^(NSString *t){ c.vaultPassword = t; }];
        return;
    }
}

@end

#pragma mark - 人设选择

@interface WAPersonaPickerViewController : UITableViewController
@property (nonatomic, strong) NSMutableArray<WAPersona *> *customList;
@end

@implementation WAPersonaPickerViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"人设选择";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.customList = [NSMutableArray arrayWithArray:WAConfig.shared.customPersonas];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                           target:self action:@selector(addCustom)];
}

- (void)addCustom {
    WAConfig *c = WAConfig.shared;
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"新增自定义人设" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"名称（如：搞笑达人）"; }];
    [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"提示词（描述说话风格）"; }];
    [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [al addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *name = [al.textFields[0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *prompt = [al.textFields[1].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!name.length || !prompt.length) return;
        NSString *pid = [NSString stringWithFormat:@"custom_%ld", (long)(time(NULL) % 1000000)];
        WAPersona *np = [[WAPersona alloc] initWithId:pid name:name prompt:prompt summary:@"自定义人设"];
        NSMutableArray *arr = [NSMutableArray arrayWithArray:c.customPersonas];
        [arr addObject:np];
        c.customPersonas = arr;
        c.currentPersonaId = pid;
        c.globalPersonaPrompt = prompt;
        [c save];
        self.customList = [NSMutableArray arrayWithArray:arr];
        [self.tableView reloadData];
    }]];
    [self presentViewController:al animated:YES completion:nil];
}

- (NSArray<WAPersona *> *)presets { return WAConfig.shared.presets; }

// 人物性格预设的 id 统一以 t_ 开头，其余为聊天场景类预设
- (NSArray<WAPersona *> *)presetsWithTrait:(BOOL)trait {
    NSMutableArray<WAPersona *> *out = [NSMutableArray array];
    for (WAPersona *p in self.presets) {
        BOOL isTrait = [p.pid hasPrefix:@"t_"];
        if (isTrait == trait) [out addObject:p];
    }
    return out;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"内置回复人设 · 为不同聊天场景准备";
    if (section == 1) return @"人物性格 · 可与上方人设同时生效";
    return @"自定义人设";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"选中后立刻生效。人设决定聊天的场景和定位，可以和下方的人物性格叠加使用；配合「记忆与拟人 → 模仿我的说话风格」会更贴近你本人的口吻。";
    if (section == 1) return @"人设和人物性格相互独立、可以同时选：先按人设的场景口吻，再叠加性格的语气和反应；也可以只选其中一个。单个聊天的独立设置见「当前聊天人设」。";
    return @"自定义人设可左滑删除。";
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return (NSInteger)[self presetsWithTrait:NO].count;
    if (section == 1) return (NSInteger)[self presetsWithTrait:YES].count + 1; // 首行：不使用人物性格
    return (NSInteger)self.customList.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    WAConfig *c = WAConfig.shared;
    WAPersona *p = nil;
    NSString *title = @"";
    NSString *subtitle = @"";
    BOOL selected = NO;
    if (indexPath.section == 0) {
        p = [self presetsWithTrait:NO][(NSUInteger)indexPath.row];
        title = p.name;
        subtitle = p.summary ?: @"";
        selected = [p.pid isEqualToString:c.currentPersonaId];
    } else if (indexPath.section == 1) {
        if (indexPath.row == 0) {
            title = @"不使用人物性格";
            subtitle = @"只按上面选中的场景人设来回复";
            selected = (c.currentTraitId.length == 0);
        } else {
            p = [self presetsWithTrait:YES][(NSUInteger)indexPath.row - 1];
            title = p.name;
            subtitle = p.summary ?: @"";
            selected = [p.pid isEqualToString:c.currentTraitId];
        }
    } else {
        p = self.customList[(NSUInteger)indexPath.row];
        title = p.name;
        subtitle = p.summary ?: @"";
        selected = [p.pid isEqualToString:c.currentPersonaId];
    }
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    if (@available(iOS 14.0, *)) {
        UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
        content.text = title;
        content.textProperties.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        content.secondaryText = subtitle.length ? subtitle : @"";
        content.secondaryTextProperties.numberOfLines = 2;
        content.secondaryTextProperties.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
        content.secondaryTextProperties.color = [UIColor secondaryLabelColor];
        [cell setContentConfiguration:content];
    } else {
        cell.textLabel.text = title;
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        cell.detailTextLabel.text = subtitle;
        cell.detailTextLabel.numberOfLines = 2;
        cell.detailTextLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightRegular];
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    cell.accessoryType = selected ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    WAConfig *c = WAConfig.shared;
    if (indexPath.section == 1) {
        // 人物性格与场景人设分开存储，互不覆盖
        WAPersona *tp = nil;
        if (indexPath.row == 0) {
            c.currentTraitId = @"";
        } else {
            tp = [self presetsWithTrait:YES][(NSUInteger)indexPath.row - 1];
            c.currentTraitId = tp.pid;
        }
        [c save];
        WADiagLog(@"人物性格切换: %@", tp ? [NSString stringWithFormat:@"%@ (%@)", tp.name, tp.pid] : @"不使用");
        [tableView reloadData];
        return; // 留在当前页，方便继续选/改场景人设，两项可同时勾选
    }
    WAPersona *p = nil;
    if (indexPath.section == 0) p = [self presetsWithTrait:NO][(NSUInteger)indexPath.row];
    else p = self.customList[(NSUInteger)indexPath.row];
    c.currentPersonaId = p.pid;
    c.globalPersonaPrompt = p.prompt;
    [c save];
    WADiagLog(@"人设切换: %@ (%@)", p.name, p.pid);
    [tableView reloadData];
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 2;
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    WAConfig *c = WAConfig.shared;
    WAPersona *p = self.customList[(NSUInteger)indexPath.row];
    NSMutableArray *arr = [NSMutableArray arrayWithArray:c.customPersonas];
    [arr removeObject:p];
    c.customPersonas = arr;
    if ([c.currentPersonaId isEqualToString:p.pid]) {
        c.currentPersonaId = @"natural";
        WAPersona *nat = [c personaWithId:@"natural"];
        c.globalPersonaPrompt = nat.prompt ?: @"";
    }
    // 同时清理各会话独立人设里对该已删除人设的引用（回退为跟随全局）
    if (c.perSessionPersona.count) {
        NSMutableDictionary *m = [NSMutableDictionary dictionaryWithDictionary:c.perSessionPersona];
        NSMutableArray *drop = [NSMutableArray array];
        for (NSString *sid in m) {
            if ([m[sid] isEqualToString:p.pid]) [drop addObject:sid];
        }
        if (drop.count) {
            [m removeObjectsForKeys:drop];
            c.perSessionPersona = [m copy];
        }
    }
    [c save];
    [self.customList removeObjectAtIndex:(NSUInteger)indexPath.row];
    [tableView deleteRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
}

@end
