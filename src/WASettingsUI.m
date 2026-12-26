#import "WASettingsUI.h"
#import "WAConfig.h"
#import "WAHistory.h"
#import "WACore.h"
#import "WAAIClient.h"
#import "WASheetUI.h"
#import "WAFriendVault.h"

static const NSInteger kWAFloatingTag = 22016;
static char kWASettingsInjectedKey;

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
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        if (sheet) {
            // Apple WWDC 底部 sheet：阻尼比 0.8 / 响应 0.3s，手势 1:1 跟随、可中断、动量投射
            sheet.detents = @[[UISheetPresentationControllerDetent mediumDetent],
                              [UISheetPresentationControllerDetent largeDetent]];
            sheet.prefersGrabberVisible = YES;
            sheet.preferredCornerRadius = 22;
            sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
        }
    }
    [presenting presentViewController:nav animated:!UIAccessibilityIsReduceMotionEnabled() completion:nil];
}

@end

#pragma mark - 设置面板

@interface WAFluidCell : UITableViewCell
@end
@implementation WAFluidCell
- (void)setHighlighted:(BOOL)highlighted animated:(BOOL)animated {
    [super setHighlighted:highlighted animated:animated];
    if (UIAccessibilityIsReduceMotionEnabled()) {
        self.contentView.transform = CGAffineTransformIdentity;
        return;
    }
    UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:0.3
                                                                       dampingRatio:0.8
                                                                         animations:^{
        self.contentView.transform = highlighted ? CGAffineTransformMakeScale(0.985, 0.985) : CGAffineTransformIdentity;
    }];
    [anim startAnimation];
}
@end

@interface WASettingsViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSArray<NSString *> *> *rows;
@property (nonatomic, strong) NSArray<NSString *> *titles;
@end

@implementation WASettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"AI 助手";
    self.titles = @[@"总开关与 API", @"自动回复", @"人设", @"历史与聊天总结", @"工具与会话", @"密友与隐藏会话"];
    self.rows = @[
        @[@"启用插件", @"API 地址 (Base URL)", @"API Key", @"模型名称", @"温度", @"最大 Token", @"请求超时(秒)", @"测试 API 连通性"],
        @[@"启用自动回复", @"允许群聊回复", @"群聊仅 @我 时回复", @"回复延迟(秒)", @"重复消息去重(秒)", @"回复最大长度", @"自动回复生效范围", @"已开启 AI 的会话", @"触发关键词"],
        @[@"当前人设", @"编辑全局人设", @"新增自定义人设", @"管理自定义人设"],
        @[@"上下文历史条数", @"从微信补拉历史", @"启用聊天总结", @"总结触发词", @"总结条数", @"总结不发到群内", @"总结提示词"],
        @[@"添加当前聊天到白名单", @"导入当前聊天历史", @"立即总结当前聊天", @"清空当前聊天历史", @"导出配置 JSON", @"重新加载配置文件", @"查看诊断日志"],
        @[@"启用会话隐藏", @"密友会话列表", @"隐藏会话列表", @"将当前聊天设为密友", @"隐藏当前聊天", @"密友会话置顶", @"恢复全部隐藏会话", @"隐藏管理密码"]
    ];
    // 毛玻璃材质 + 降低透明度无障碍适配
    if (UIAccessibilityIsReduceTransparencyEnabled()) {
        self.tableView.backgroundView = nil;
        self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    } else {
        UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:
            [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial]];
        self.tableView.backgroundView = glass;
    }
    if (@available(iOS 15.0, *)) {
        self.navigationController.navigationBar.prefersLargeTitles = YES;
        self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    }
    [self refresh];
}

- (void)refresh {
    [self.tableView reloadData];
}

- (void)waCloseSettings {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    NSArray<NSString *> *footers = @[
        @"配置模型接口与总开关。修改后点「测试 API 连通性」验证。",
        @"自动回复默认关闭：在聊天页右上角点 AI 按钮（或聊天详情底部开关）逐个会话开启后才生效。",
        @"人设决定 AI 的说话风格与角色，可针对单个会话指定。",
        @"控制 AI 理解上下文所需的历史消息与群聊总结。",
        @"会话级工具与诊断信息。",
        @"密友与隐藏会话为实验性功能。"
    ];
    return (section < (NSInteger)footers.count) ? footers[(NSUInteger)section] : nil;
}

- (BOOL)isSwitchRowForIndexPath:(NSIndexPath *)indexPath {
    NSInteger s = indexPath.section, r = indexPath.row;
    if (s == 0) return r == 0;
    if (s == 1) return r == 0 || r == 1 || r == 2;
    if (s == 3) return r == 1 || r == 2 || r == 5;
    if (s == 5) return r == 0 || r == 5;
    return NO;
}

- (BOOL)switchValueForIndexPath:(NSIndexPath *)indexPath {
    WAConfig *c = WAConfig.shared;
    NSInteger s = indexPath.section, r = indexPath.row;
    if (s == 0) return c.enabled;
    if (s == 1) { if (r == 0) return c.autoReplyEnabled; if (r == 1) return c.allowGroups; if (r == 2) return c.onlyWhenMentioned; }
    if (s == 3) { if (r == 1) return c.loadHistoryFromWeChat; if (r == 2) return c.summaryEnabled; if (r == 5) return !c.summarySendToChat; }
    if (s == 5) { if (r == 0) return c.vaultHideEnabled; if (r == 5) return c.vaultTopEnabled; }
    return NO;
}

- (void)waSwitchChanged:(UISwitch *)sw {
    NSInteger tag = sw.tag;
    NSInteger s = tag / 100, r = tag % 100;
    WAConfig *c = WAConfig.shared;
    BOOL v = sw.isOn;
    if (s == 0 && r == 0) {
        c.enabled = v;
    } else if (s == 1) {
        if (r == 0) c.autoReplyEnabled = v;
        else if (r == 1) c.allowGroups = v;
        else if (r == 2) c.onlyWhenMentioned = v;
    } else if (s == 3) {
        if (r == 1) c.loadHistoryFromWeChat = v;
        else if (r == 2) c.summaryEnabled = v;
        else if (r == 5) c.summarySendToChat = !v;
    } else if (s == 5) {
        if (r == 0) {
            c.vaultHideEnabled = v;
            if (v) dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
        } else if (r == 5) {
            c.vaultTopEnabled = v;
            if (v) dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault applyFavoriteTop]; });
        }
    }
    [c save];
    WADiagLog(@"设置页开关变更: 节=%ld 行=%ld 值=%d", (long)s, (long)r, v);
}

- (NSString *)valueForIndexPath:(NSIndexPath *)indexPath {
    WAConfig *c = WAConfig.shared;
    switch (indexPath.section) {
        case 0:
            switch (indexPath.row) {
                case 0: return c.enabled ? @"开" : @"关";
                case 1: return c.baseURL;
                case 2: return c.apiKey.length ? @"已填写（点击修改）" : @"未填写";
                case 3: return c.model;
                case 4: return [NSString stringWithFormat:@"%.2f", c.temperature];
                case 5: return [NSString stringWithFormat:@"%ld", (long)c.maxTokens];
                case 6: return [NSString stringWithFormat:@"%.0f", c.timeout];
                case 7: return @"点击测试";
                default: return @"";
            }
        case 1:
            switch (indexPath.row) {
                case 0: return c.autoReplyEnabled ? @"开" : @"关";
                case 1: return c.allowGroups ? @"开" : @"关";
                case 2: return c.onlyWhenMentioned ? @"开" : @"关";
                case 3: return [NSString stringWithFormat:@"%.1f", c.replyDelaySeconds];
                case 4: return [NSString stringWithFormat:@"%.0f", c.cooldownSeconds];
                case 5: return [NSString stringWithFormat:@"%ld", (long)c.replyMaxLength];
                case 6: return @"按会话开关（默认关）";
                case 7: return [NSString stringWithFormat:@"%lu 个会话", (unsigned long)c.allowedSessions.count];
                case 8: return c.keywords.count ? [c.keywords componentsJoinedByString:@","] : @"全部消息";
                default: return @"";
            }
        case 2:
            switch (indexPath.row) {
                case 0: {
                    WAPersona *p = [c personaWithId:c.currentPersonaId];
                    return p ? p.name : c.currentPersonaId;
                }
                default: return @"";
            }
        case 3:
            switch (indexPath.row) {
                case 0: return [NSString stringWithFormat:@"%ld 条", (long)c.historyMaxMessages];
                case 1: return c.loadHistoryFromWeChat ? @"开" : @"关";
                case 2: return c.summaryEnabled ? @"开" : @"关";
                case 3: return c.summaryTrigger;
                case 4: return [NSString stringWithFormat:@"%ld 条", (long)c.summaryMessageCount];
                case 5: return c.summarySendToChat ? @"关（仅弹窗）" : @"开（仅弹窗）";
                default: return @"";
            }
        case 5:
            switch (indexPath.row) {
                case 0: return c.vaultHideEnabled ? @"开" : @"关";
                case 1: return [NSString stringWithFormat:@"%lu 个密友", (unsigned long)c.vaultFavoriteSessions.count];
                case 2: return [NSString stringWithFormat:@"%lu 个隐藏", (unsigned long)c.vaultHiddenSessions.count];
                case 3: {
                    NSString *cur = WAFindCurrentChatSession();
                    return cur.length ? ([c isSessionFavorite:cur] ? @"已设为密友" : @"点击设为密友") : @"不在聊天页";
                }
                case 4: {
                    NSString *cur = WAFindCurrentChatSession();
                    return cur.length ? ([c isSessionHidden:cur] ? @"已隐藏" : @"点击隐藏") : @"不在聊天页";
                }
                case 5: return c.vaultTopEnabled ? @"开" : @"关";
                default: return @"";
            }
        default: return @"";
    }
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return self.rows.count; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section { return self.titles[section]; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return self.rows[section].count; }

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    WAFluidCell *cell = [tableView dequeueReusableCellWithIdentifier:@"WACell"];
    if (!cell) {
        cell = [[WAFluidCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"WACell"];
    }
    cell.textLabel.text = self.rows[indexPath.section][indexPath.row];
    cell.textLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:17 weight:UIFontWeightRegular]];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.textColor = [UIColor labelColor];
    if ([self isSwitchRowForIndexPath:indexPath]) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [self switchValueForIndexPath:indexPath];
        sw.tag = indexPath.section * 100 + indexPath.row;
        [sw addTarget:self action:@selector(waSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.accessoryType = UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.detailTextLabel.text = nil;
        return cell;
    }
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.detailTextLabel.text = [self valueForIndexPath:indexPath];
    cell.detailTextLabel.font = [[UIFontMetrics defaultMetrics] scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightRegular]];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if ([self isSwitchRowForIndexPath:indexPath]) return;
    WAConfig *c = WAConfig.shared;
    __weak typeof(self) weakSelf = self;
    void (^done)(void) = ^{
        [c save];
        [weakSelf refresh];
    };

    void (^editText)(NSString *, NSString *, BOOL, void (^)(NSString *)) =
        ^(NSString *title, NSString *value, BOOL secure, void (^cb)(NSString *)) {
        WASheetAction *save = [[WASheetAction alloc] initWithTitle:@"保存" primary:YES handler:^(NSString *s) {
            cb(s ?: @"");
            done();
        }];
        WASheetAction *cancel = [[WASheetAction alloc] initWithTitle:@"取消" primary:NO handler:nil];
        [WASheetUI presentFrom:weakSelf title:title message:nil textValue:value ?: @""
                        secure:secure placeholder:nil actions:@[save, cancel]];
    };

    void (^toggle)(NSString *, BOOL, void (^)(BOOL)) = ^(NSString *title, BOOL cur, void (^cb)(BOOL)) {
        WASheetAction *on = [[WASheetAction alloc] initWithTitle:@"开启" primary:YES handler:^(NSString *s) { cb(YES); done(); }];
        WASheetAction *off = [[WASheetAction alloc] initWithTitle:@"关闭" primary:NO handler:^(NSString *s) { cb(NO); done(); }];
        [WASheetUI presentFrom:weakSelf title:title message:cur ? @"当前已开启" : @"当前已关闭"
                     textValue:nil secure:NO placeholder:nil actions:@[on, off]];
    };

    void (^editNumber)(NSString *, double, void (^)(double)) = ^(NSString *title, double cur, void (^cb)(double)) {
        editText(title, [NSString stringWithFormat:@"%g", cur], NO, ^(NSString *s) {
            cb([s doubleValue]);
        });
    };

    if (indexPath.section == 0) {
        switch (indexPath.row) {
            case 0: { toggle(@"启用插件", c.enabled, ^(BOOL v){ c.enabled = v; });
            } break;
            case 1: { editText(@"API 地址", c.baseURL, NO, ^(NSString *s){ c.baseURL = s; });
            } break;
            case 2: { editText(@"API Key", c.apiKey, YES, ^(NSString *s){ c.apiKey = s; });
            } break;
            case 3: { editText(@"模型名称", c.model, NO, ^(NSString *s){ c.model = s; });
            } break;
            case 4: { editNumber(@"温度 (0~2)", c.temperature, ^(double v){ c.temperature = MIN(MAX(v, 0), 2); });
            } break;
            case 5: { editNumber(@"最大 Token", c.maxTokens, ^(double v){ c.maxTokens = (NSInteger)MAX(64, v); });
            } break;
            case 6: { editNumber(@"请求超时(秒)", c.timeout, ^(double v){ c.timeout = MAX(10, v); });
            } break;
            case 7: {
                WASheetAction *close = [[WASheetAction alloc] initWithTitle:@"好" primary:YES handler:nil];
                WAFluidSheetViewController *sheet = [[WAFluidSheetViewController alloc] initWithTitle:@"API 连通测试"
                    message:@"正在向当前接口发送测试请求…" textValue:nil secure:NO placeholder:nil actions:@[close]];
                [self presentViewController:sheet animated:!UIAccessibilityIsReduceMotionEnabled() completion:nil];
                if (@available(iOS 15.0, *)) {
                    sheet.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent mediumDetent],
                                                                  [UISheetPresentationControllerDetent largeDetent]];
                    sheet.sheetPresentationController.prefersGrabberVisible = YES;
                    sheet.sheetPresentationController.preferredCornerRadius = 22;
                }
                [[WAAIClient shared] testConnectionWithCompletion:^(BOOL ok, NSString *message) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        sheet.title = ok ? @"连通成功" : @"连通失败";
                        sheet.messageLabel.text = message;
                    });
                }];
                break;
            }
        }
        return;
    }
    if (indexPath.section == 1) {
        switch (indexPath.row) {
            case 0: { toggle(@"启用自动回复", c.autoReplyEnabled, ^(BOOL v){ c.autoReplyEnabled = v; });
            } break;
            case 1: { toggle(@"允许群聊回复", c.allowGroups, ^(BOOL v){ c.allowGroups = v; });
            } break;
            case 2: { toggle(@"群聊仅 @我 时回复", c.onlyWhenMentioned, ^(BOOL v){ c.onlyWhenMentioned = v; });
            } break;
            case 3: { editNumber(@"回复延迟(秒)", c.replyDelaySeconds, ^(double v){ c.replyDelaySeconds = MAX(0, v); });
            } break;
            case 4: { editNumber(@"重复消息去重(秒)", c.cooldownSeconds, ^(double v){ c.cooldownSeconds = MAX(0, v); });
            } break;
            case 5: { editNumber(@"回复最大长度", c.replyMaxLength, ^(double v){ c.replyMaxLength = (NSInteger)MAX(0, v); });
            } break;
            case 6: {
                [self alertMessage:@"自动回复已改为逐会话开关：默认全部关闭，请在 聊天详情 页面底部打开「启用 AI 助手」后再生效。"];
            } break;
            case 7: {
                editText(@"白名单会话（每行一个 wxid_xxx 或 群id@chatroom）", [c.allowedSessions componentsJoinedByString:@"\n"], NO, ^(NSString *s) {
                    NSMutableArray *arr = [NSMutableArray array];
                    for (NSString *line in [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                        NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        if (t.length) [arr addObject:t];
                    }
                    c.allowedSessions = arr;
                });
                break;
            }
            case 8: {
                editText(@"触发关键词（逗号分隔，留空=全部）", [c.keywords componentsJoinedByString:@","], NO, ^(NSString *s) {
                    NSMutableArray *arr = [NSMutableArray array];
                    for (NSString *t in [s componentsSeparatedByString:@","]) {
                        NSString *k = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        if (k.length) [arr addObject:k];
                    }
                    c.keywords = arr;
                });
                break;
            }
        }
        return;
    }
    if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            NSMutableArray *names = [NSMutableArray array];
            NSMutableArray *ids = [NSMutableArray array];
            for (WAPersona *p in [c allPersonas]) { [names addObject:p.name]; [ids addObject:p.pid]; }
            UIAlertController *al = [UIAlertController alertControllerWithTitle:@"选择人设" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            for (NSInteger i = 0; i < ids.count; i++) {
                [al addAction:[UIAlertAction actionWithTitle:names[i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                    c.currentPersonaId = ids[i];
                    WAPersona *p = [c personaWithId:ids[i]];
                    if (p) c.globalPersonaPrompt = p.prompt;
                    done();
                }]];
            }
            [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:al animated:YES completion:nil];
        } else if (indexPath.row == 1) {
            editText(@"全局人设 / 系统提示词", c.globalPersonaPrompt, NO, ^(NSString *s){ c.globalPersonaPrompt = s; });
        } else if (indexPath.row == 2) {
            UIAlertController *al = [UIAlertController alertControllerWithTitle:@"新增自定义人设"
                                                                        message:@"名称与系统提示词" preferredStyle:UIAlertControllerStyleAlert];
            [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"人设名称"; }];
            [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = @"人设提示词（你是……）"; }];
            [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [al addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                NSString *name = al.textFields[0].text ?: @"";
                NSString *prompt = al.textFields[1].text ?: @"";
                if (!name.length || !prompt.length) return;
                NSString *pid = [NSString stringWithFormat:@"custom_%ld", (long)(time(NULL) % 1000000)];
                WAPersona *p = [[WAPersona alloc] initWithId:pid name:name prompt:prompt];
                NSMutableArray *arr = [NSMutableArray arrayWithArray:c.customPersonas];
                [arr addObject:p];
                c.customPersonas = arr;
                c.currentPersonaId = pid;
                c.globalPersonaPrompt = prompt;
                done();
            }]];
            [self presentViewController:al animated:YES completion:nil];
        } else if (indexPath.row == 3) {
            if (!c.customPersonas.count) {
                [self alertMessage:@"暂无自定义人设"];
                return;
            }
            UIAlertController *al = [UIAlertController alertControllerWithTitle:@"删除自定义人设" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
            for (WAPersona *p in c.customPersonas) {
                [al addAction:[UIAlertAction actionWithTitle:p.name style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
                    NSMutableArray *arr = [NSMutableArray array];
                    for (WAPersona *q in c.customPersonas) {
                        if (![q.pid isEqualToString:p.pid]) [arr addObject:q];
                    }
                    c.customPersonas = arr;
                    if ([c.currentPersonaId isEqualToString:p.pid]) {
                        c.currentPersonaId = @"natural";
                        WAPersona *nat = [c personaWithId:@"natural"];
                        c.globalPersonaPrompt = nat.prompt ?: @"你是微信好友，结合历史上下文自然回复。";
                    }
                    done();
                }]];
            }
            [al addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:al animated:YES completion:nil];
        }
        return;
    }
    if (indexPath.section == 3) {
        switch (indexPath.row) {
            case 0: { editNumber(@"上下文历史条数", c.historyMaxMessages, ^(double v){ c.historyMaxMessages = (NSInteger)MAX(4, v); });
            } break;
            case 1: { toggle(@"从微信补拉历史", c.loadHistoryFromWeChat, ^(BOOL v){ c.loadHistoryFromWeChat = v; });
            } break;
            case 2: { toggle(@"启用聊天总结", c.summaryEnabled, ^(BOOL v){ c.summaryEnabled = v; });
            } break;
            case 3: { editText(@"总结触发词", c.summaryTrigger, NO, ^(NSString *s){ c.summaryTrigger = s; });
            } break;
            case 4: { editNumber(@"总结条数", c.summaryMessageCount, ^(double v){ c.summaryMessageCount = (NSInteger)MAX(5, v); });
            } break;
            case 5: { toggle(@"总结结果不发到群内（仅弹窗）", !c.summarySendToChat, ^(BOOL v){ c.summarySendToChat = !v; });
            } break;
            case 6: { editText(@"总结系统提示词", c.summarySystemPrompt, NO, ^(NSString *s){ c.summarySystemPrompt = s; });
            } break;
        }
        return;
    }
    if (indexPath.section == 4) {
        NSString *cur = WAFindCurrentChatSession();
        switch (indexPath.row) {
            case 0: {
                if (!cur.length) { [self alertMessage:@"当前不在聊天页面"]; return; }
                if ([c isSessionAllowed:cur]) { [self alertMessage:@"当前会话已启用 AI"]; return; }
                [c setSessionEnabled:cur enabled:YES];
                done();
                [self alertMessage:[NSString stringWithFormat:@"已启用：%@", cur]];
                break;
            }
            case 1: {
                if (!cur.length) { [self alertMessage:@"当前不在聊天页面"]; return; }
                [WAHistory.shared loadFromWeChatForSession:cur limit:c.loadHistoryCount completion:^(NSInteger n) {
                    [self alertMessage:[NSString stringWithFormat:@"已补拉 %ld 条历史消息", (long)n]];
                }];
                break;
            }
            case 2: {
                if (!cur.length) { [self alertMessage:@"当前不在聊天页面"]; return; }
                [[WACore shared] triggerSummaryForSession:cur count:c.summaryMessageCount];
                [self waCloseSettings];
                break;
            }
            case 3: {
                if (!cur.length) { [self alertMessage:@"当前不在聊天页面"]; return; }
                [WAHistory.shared clearSession:cur];
                [self alertMessage:@"已清空当前会话的插件缓存历史"];
                break;
            }
            case 4: {
                NSError *err = nil;
                NSData *data = [NSJSONSerialization dataWithJSONObject:[c toDict] options:NSJSONWritingPrettyPrinted error:&err];
                NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : err.localizedDescription;
                [UIPasteboard generalPasteboard].string = json ?: @"";
                [self alertMessage:@"配置 JSON 已复制到剪贴板"];
                break;
            }
            case 5:
                [c load];
                [self refresh];
                [self alertMessage:@"已重新读取配置文件"];
                break;
            case 6:
                [self alertMessage:WADiagReadTail()];
                break;
        }
    }
    if (indexPath.section == 5) {
        NSString *cur = WAFindCurrentChatSession();
        switch (indexPath.row) {
            case 0: { toggle(@"启用会话隐藏", c.vaultHideEnabled, ^(BOOL v){
                c.vaultHideEnabled = v;
                if (v) dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
            });
            } break;
            case 1: {
                editText(@"密友会话列表（每行一个 wxid_xxx 或 群id@chatroom）",
                         [c.vaultFavoriteSessions componentsJoinedByString:@"\n"], NO, ^(NSString *s) {
                    NSMutableArray *arr = [NSMutableArray array];
                    for (NSString *line in [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                        NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        if (t.length) [arr addObject:t];
                    }
                    c.vaultFavoriteSessions = arr;
                });
                break;
            }
            case 2: {
                editText(@"隐藏会话列表（每行一个 wxid_xxx 或 群id@chatroom）",
                         [c.vaultHiddenSessions componentsJoinedByString:@"\n"], NO, ^(NSString *s) {
                    NSMutableArray *arr = [NSMutableArray array];
                    for (NSString *line in [s componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
                        NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                        if (t.length) [arr addObject:t];
                    }
                    c.vaultHiddenSessions = arr;
                    dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
                });
                break;
            }
            case 3: {
                if (!cur.length) { [self alertMessage:@"当前不在聊天页面"]; return; }
                BOOL fav = ![c isSessionFavorite:cur];
                [c setSessionFavorite:cur favorite:fav];
                done();
                [self alertMessage:fav ? @"已将当前聊天加入密友" : @"已将当前聊天移出密友"];
                break;
            }
            case 4: {
                if (!cur.length) { [self alertMessage:@"当前不在聊天页面"]; return; }
                BOOL hide = ![c isSessionHidden:cur];
                [c setSessionHidden:cur hidden:hide];
                if (hide && !c.vaultHideEnabled) c.vaultHideEnabled = YES;
                done();
                dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
                [self alertMessage:hide ? @"已隐藏当前聊天（可在设置中恢复）" : @"已恢复当前聊天"];
                break;
            }
            case 5: { toggle(@"密友会话置顶", c.vaultTopEnabled, ^(BOOL v){
                c.vaultTopEnabled = v;
                if (v) {
                    dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault applyFavoriteTop]; });
                }
            });
            } break;
            case 6: {
                [c clearHiddenSessions];
                done();
                dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
                [self alertMessage:@"已恢复全部隐藏会话"];
                break;
            }
            case 7: {
                editText(@"隐藏管理密码（可选）", c.vaultPassword, YES, ^(NSString *s){ c.vaultPassword = s; });
                break;
            }
        }
    }
}

- (void)alertMessage:(NSString *)msg {
    WASheetAction *ok = [[WASheetAction alloc] initWithTitle:@"好" primary:YES handler:nil];
    [WASheetUI presentFrom:self title:@"AI 助手" message:msg textValue:nil
                    secure:NO placeholder:nil actions:@[ok]];
}

@end
