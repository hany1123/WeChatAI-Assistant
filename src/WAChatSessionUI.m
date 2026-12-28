// 聊天窗口内的「当前聊天设置」面板（只影响当前会话的设置全部收拢到这里）
#import "WAChatSessionUI.h"
#import "WAConfig.h"
#import "WACore.h"
#import "WAHistory.h"
#import "WAMemory.h"
#import "WAFriendVault.h"
#import "WAConceal.h"
#import "WASheetUI.h"
#import <UIKit/UIKit.h>

@interface WAChatPersonaPickerViewController : UITableViewController
@property (nonatomic, copy) NSString *session;
@property (nonatomic, strong) NSArray<WAPersona *> *presets;
@property (nonatomic, strong) NSArray<WAPersona *> *customList;
- (instancetype)initWithSession:(NSString *)session;
@end

@interface WAChatSessionViewController ()
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSArray<NSString *> *sectionFooters;
@end

@implementation WAChatSessionViewController

- (instancetype)initWithSession:(NSString *)session {
    if (self = [super initWithStyle:UITableViewStyleInsetGrouped]) {
        _session = [session copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"当前聊天设置";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:@"完成"
                                                                              style:UIBarButtonItemStyleDone
                                                                             target:self action:@selector(closePanel)];
    [self buildModel];
    [self.tableView reloadData];
}

- (void)closePanel {
    __weak typeof(self) weakSelf = self;
    [self dismissViewControllerAnimated:YES completion:^{
        if (weakSelf.onChange) weakSelf.onChange();
    }];
}

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title {
    return @{@"k": key, @"type": type, @"t": title};
}

- (void)buildModel {
    NSString *display = [WAFriendVault displayNameForSession:self.session];
    if (!display.length) display = self.session ?: @"";
    NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithArray:@[@"当前聊天", @"记忆与风格", @"主动与总结"]];
    NSMutableArray<NSString *> *footers = [NSMutableArray arrayWithArray:@[
        [NSString stringWithFormat:@"当前会话：%@", display ?: @""],
        @"说话风格画像和长期记忆都只属于当前这个聊天，不会影响其他会话。",
        @"仅在微信前台且处于 8:00–23:00 时检查；主动消息每会话每日有上限。"
    ]];
    NSMutableArray<NSArray<NSDictionary *> *> *sections = [NSMutableArray arrayWithArray:@[
        @[
            [self row:@"sessionAutoReply" type:@"sw" title:@"自动回复当前聊天"],
            [self row:@"sessionWhitelist" type:@"val" title:@"允许当前聊天自动回复"],
            [self row:@"persona" type:@"val" title:@"当前人设"]
        ],
        @[
            [self row:@"styleProfile" type:@"val" title:@"我的说话风格画像"],
            [self row:@"learnStyle" type:@"val" title:@"学习我的说话风格"],
            [self row:@"viewMemory" type:@"val" title:@"查看当前会话记忆"],
            [self row:@"clearMemory" type:@"val" title:@"清空当前会话记忆"]
        ],
        @[
            [self row:@"recordedCount" type:@"val" title:@"已记录的消息条数"],
            [self row:@"triggerProactive" type:@"val" title:@"立即向当前聊天发起话题"],
            [self row:@"summarizeCurrent" type:@"val" title:@"立即总结当前聊天"],
            [self row:@"clearCurrent" type:@"val" title:@"清空当前聊天记录"]
        ]
    ]];
    // 密友隐藏态下不显示「密友与隐藏」入口，临时解锁（搜索框密码/Face ID）后才恢复
    if (![WAConceal isConcealed]) {
        [titles addObject:@"密友与隐藏"];
        [footers addObject:@"开启密友后，加入密友列表的会话会从微信首页会话列表隐藏；隐藏会话同样只在首页隐藏，聊天记录不受影响。"];
        [sections addObject:@[
            [self row:@"favCurrent" type:@"val" title:@"将当前聊天设为密友"],
            [self row:@"hideCurrent" type:@"val" title:@"隐藏当前聊天"]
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
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)self.sections.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.sections[(NSUInteger)section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.sectionTitles[(NSUInteger)section];
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return self.sectionFooters[(NSUInteger)section];
}

- (NSString *)valueForRow:(NSDictionary *)row {
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"sessionAutoReply"] || [k isEqualToString:@"sessionWhitelist"]) {
        return [c isSessionAllowed:self.session] ? @"已开启" : @"未开启";
    }
    if ([k isEqualToString:@"persona"]) {
        NSString *pid = [c sessionPersonaId:self.session];
        NSString *name = pid ? ([c personaWithId:pid].name ?: @"自然好友") : ([c personaWithId:c.currentPersonaId].name ?: @"自然好友");
        NSString *tid = [c sessionTraitId:self.session];
        NSString *effectiveTid = tid ?: (c.currentTraitId.length ? c.currentTraitId : nil);
        WAPersona *tp = effectiveTid ? [c personaWithId:effectiveTid] : nil;
        if (tp) name = [NSString stringWithFormat:@"%@ + %@", name, tp.name];
        return pid ? [NSString stringWithFormat:@"%@（独立）", name] : [NSString stringWithFormat:@"%@（跟随全局）", name];
    }
    if ([k isEqualToString:@"styleProfile"]) {
        return [[WAMemory shared] styleForSession:self.session].length ? @"已学习" : @"未学习";
    }
    if ([k isEqualToString:@"learnStyle"]) return @"点击学习";
    if ([k isEqualToString:@"viewMemory"]) {
        return [[WAMemory shared] memoryForSession:self.session].length ? @"查看" : @"暂无";
    }
    if ([k isEqualToString:@"clearMemory"]) return @"清空";
    if ([k isEqualToString:@"recordedCount"]) {
        NSUInteger n = [[WAHistory shared] recentMessagesForSession:self.session limit:10000].count;
        return [NSString stringWithFormat:@"%lu 条", (unsigned long)n];
    }
    if ([k isEqualToString:@"triggerProactive"]) return @"测试";
    if ([k isEqualToString:@"summarizeCurrent"]) return @"立即总结";
    if ([k isEqualToString:@"clearCurrent"]) return @"清空";
    if ([k isEqualToString:@"favCurrent"]) return [c isSessionFavorite:self.session] ? @"已设为密友" : @"未加入";
    if ([k isEqualToString:@"hideCurrent"]) return [c isSessionHidden:self.session] ? @"已隐藏" : @"未隐藏";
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
        sw.on = [WAConfig.shared isSessionAllowed:self.session];
        sw.onTintColor = [UIColor systemGreenColor];
        [sw addTarget:self action:@selector(sessionSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSString *v = [self valueForRow:row];
    if (@available(iOS 14.0, *)) {
        UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
        content.text = row[@"t"];
        content.textProperties.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
        content.textProperties.color = [UIColor labelColor];
        content.secondaryText = v.length ? v : nil;
        content.secondaryTextProperties.color = ([k isEqualToString:@"learnStyle"] || [k isEqualToString:@"triggerProactive"] || [k isEqualToString:@"summarizeCurrent"]) ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
        [cell setContentConfiguration:content];
    } else {
        cell.detailTextLabel.text = v;
        cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    }
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)sessionSwitchChanged:(UISwitch *)sw {
    [[WAConfig shared] setSessionEnabled:self.session enabled:sw.isOn];
    WADiagLog(@"当前聊天设置: 自动回复 %@ -> %@", self.session, sw.isOn ? @"开" : @"关");
    if (self.onChange) self.onChange();
    [self.tableView reloadData];
}

- (void)alertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

#pragma mark Actions

- (void)editStyleProfile {
    NSString *sid = self.session;
    __weak typeof(self) weakSelf = self;
    NSString *style = [[WAMemory shared] styleForSession:sid];
    [WASheetUI presentEditorFrom:self
                           title:@"我的说话风格画像"
                         message:@"由你本人在该会话中真实发送的消息学习得到，可手动修改"
                     initialText:style
                     placeholder:@"尚未学习"
                          secure:NO
                          onSave:^(NSString *text) {
        [[WAMemory shared] setStyle:text ?: @"" forSession:sid];
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }];
}

- (void)learnStyleForCurrentSession {
    NSString *sid = self.session;
    __weak typeof(self) weakSelf = self;
    WADiagLog(@"当前聊天设置: 开始学习说话风格 %@", sid);
    [[WAMemory shared] learnStyleForSession:sid completion:^(NSString *style, NSInteger n) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.tableView reloadData];
            if (style.length) {
                [weakSelf alertTitle:@"学习完成" message:[NSString stringWithFormat:@"已从 %ld 条你本人的消息中学习到：\n%@", (long)n, style]];
            } else {
                [weakSelf alertTitle:@"样本不足" message:[NSString stringWithFormat:@"只找到 %ld 条你本人发的消息（至少 5 条才能学习）。先在微信里多聊几句再试。", (long)n]];
            }
        });
    }];
}

#pragma mark Table Delegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"sessionWhitelist"]) {
        BOOL now = ![c isSessionAllowed:self.session];
        [c setSessionEnabled:self.session enabled:now];
        [self.tableView reloadData];
        return;
    }
    if ([k isEqualToString:@"persona"]) {
        WAChatPersonaPickerViewController *picker = [[WAChatPersonaPickerViewController alloc] initWithSession:self.session];
        [self.navigationController pushViewController:picker animated:YES];
        return;
    }
    if ([k isEqualToString:@"styleProfile"]) {
        [self editStyleProfile];
        return;
    }
    if ([k isEqualToString:@"learnStyle"]) {
        [self learnStyleForCurrentSession];
        return;
    }
    if ([k isEqualToString:@"viewMemory"]) {
        NSString *mem = [[WAMemory shared] memoryForSession:self.session];
        [self alertTitle:@"当前会话长期记忆" message:mem.length ? mem : @"暂无记忆（聊天 3 轮后自动生成）"];
        return;
    }
    if ([k isEqualToString:@"clearMemory"]) {
        [[WAMemory shared] clearForSession:self.session];
        [self.tableView reloadData];
        [self alertTitle:@"已清空" message:@"已清空当前会话的长期记忆与风格画像"];
        return;
    }
    if ([k isEqualToString:@"recordedCount"]) {
        NSArray<WAMessage *> *all = [[WAHistory shared] recentMessagesForSession:self.session limit:10000];
        NSArray<WAMessage *> *recent = [[WAHistory shared] recentMessagesForSession:self.session limit:c.historyMaxMessages];
        [self alertTitle:@"已记录的消息" message:[NSString stringWithFormat:@"当前会话插件已记录 %lu 条消息（每次回复会带最近 %lu 条作为上下文）。\n\n从插件运行起开始累计并持久保存，重启微信不丢失；更早的微信历史记录因宿主接口在 8.0.75 上会崩溃，暂不读取。", (unsigned long)all.count, (unsigned long)recent.count]];
        return;
    }
    if ([k isEqualToString:@"triggerProactive"]) {
        [[WACore shared] triggerProactiveForSession:self.session];
        [self alertTitle:@"已触发" message:[NSString stringWithFormat:@"正在为当前聊天生成并发送一条主动消息…\n%@", self.session]];
        return;
    }
    if ([k isEqualToString:@"summarizeCurrent"]) {
        [[WACore shared] triggerSummaryForSession:self.session count:c.summaryMessageCount];
        __weak typeof(self) weakSelf = self;
        [self dismissViewControllerAnimated:YES completion:^{
            if (weakSelf.onChange) weakSelf.onChange();
        }];
        return;
    }
    if ([k isEqualToString:@"clearCurrent"]) {
        [[WAHistory shared] clearSession:self.session];
        [self.tableView reloadData];
        [self alertTitle:@"已清空" message:@"已清空当前会话的插件缓存历史"];
        return;
    }
    if ([k isEqualToString:@"favCurrent"]) {
        BOOL fav = ![c isSessionFavorite:self.session];
        [c setSessionFavorite:self.session favorite:fav];
        if (fav && !c.vaultEnabled) c.vaultEnabled = YES;
        [c save];
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
        [self.tableView reloadData];
        [self alertTitle:@"已更新" message:fav ? [NSString stringWithFormat:@"已将当前聊天加入密友：%@", self.session] : [NSString stringWithFormat:@"已将当前聊天移出密友：%@", self.session]];
        return;
    }
    if ([k isEqualToString:@"hideCurrent"]) {
        BOOL hide = ![c isSessionHidden:self.session];
        [c setSessionHidden:self.session hidden:hide];
        if (hide && !c.vaultHideEnabled) c.vaultHideEnabled = YES;
        [c save];
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
        [self.tableView reloadData];
        [self alertTitle:@"已更新" message:hide ? [NSString stringWithFormat:@"已隐藏当前聊天：%@", self.session] : [NSString stringWithFormat:@"已恢复当前聊天：%@", self.session]];
        return;
    }
}

@end

#pragma mark - 当前聊天独立人设选择

@implementation WAChatPersonaPickerViewController

- (instancetype)initWithSession:(NSString *)session {
    if (self = [super initWithStyle:UITableViewStyleInsetGrouped]) {
        _session = [session copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"当前聊天人设";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.backgroundColor = [UIColor systemGroupedBackgroundColor];
    [self reloadPersonas];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadPersonas];
    [self.tableView reloadData];
}

- (void)reloadPersonas {
    WAConfig *c = WAConfig.shared;
    self.presets = c.presets ?: @[];
    self.customList = c.customPersonas ?: @[];
}

// 人物性格预设的 id 统一以 t_ 开头，其余为聊天场景类预设
- (NSArray<WAPersona *> *)presetsWithTrait:(BOOL)trait {
    NSMutableArray<WAPersona *> *out = [NSMutableArray array];
    for (WAPersona *p in self.presets) {
        BOOL isTrait = [p.pid hasPrefix:@"t_"];
        if (isTrait == trait) [out addObject:p];
    }
    return out;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 4; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return @"默认";
    if (section == 1) return @"内置回复人设（仅当前聊天独立生效）";
    if (section == 2) return @"人物性格（可与上方人设同时生效）";
    return @"自定义人设";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) return @"跟随全局人设时，在「设置 → 人设」切换全局人设会同步影响当前聊天；选择下方人设后当前聊天独立使用，不影响其他会话。";
    if (section == 2) return @"人设和人物性格相互独立、可以同时选：人设决定场景和定位，人物性格决定语气和反应；不选性格则跟随全局性格设置。";
    if (section == 3 && self.customList.count == 0) return @"暂无自定义人设，可到「设置 → 人设」新增。";
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 1;
    if (section == 1) return (NSInteger)[self presetsWithTrait:NO].count;
    if (section == 2) return (NSInteger)[self presetsWithTrait:YES].count + 1; // 首行：跟随全局性格
    return (NSInteger)self.customList.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    WAConfig *c = WAConfig.shared;
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    NSString *title = @"";
    NSString *subtitle = @"";
    BOOL selected = NO;
    if (indexPath.section == 0) {
        WAPersona *g = [c personaWithId:c.currentPersonaId];
        title = @"跟随全局";
        subtitle = [NSString stringWithFormat:@"当前全局人设：%@", g.name ?: @"自然好友"];
        selected = ([c sessionPersonaId:self.session] == nil);
    } else if (indexPath.section == 2) {
        if (indexPath.row == 0) {
            WAPersona *gt = c.currentTraitId.length ? [c personaWithId:c.currentTraitId] : nil;
            title = @"跟随全局";
            subtitle = gt ? [NSString stringWithFormat:@"当前全局人物性格：%@", gt.name] : @"当前全局未设置人物性格";
            selected = ([c sessionTraitId:self.session] == nil);
        } else {
            WAPersona *p = [self presetsWithTrait:YES][(NSUInteger)indexPath.row - 1];
            title = p.name;
            subtitle = p.summary ?: @"";
            selected = [[c sessionTraitId:self.session] isEqualToString:p.pid];
        }
    } else {
        WAPersona *p = nil;
        if (indexPath.section == 1) p = [self presetsWithTrait:NO][(NSUInteger)indexPath.row];
        else p = self.customList[(NSUInteger)indexPath.row];
        title = p.name;
        subtitle = p.summary ?: @"";
        selected = [[c sessionPersonaId:self.session] isEqualToString:p.pid];
    }
    if (@available(iOS 14.0, *)) {
        UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
        content.text = title;
        content.textProperties.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        content.secondaryText = subtitle.length ? subtitle : nil;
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
    if (indexPath.section == 0) {
        [c setSessionPersonaId:nil forSession:self.session];
    } else if (indexPath.section == 1) {
        WAPersona *p = [self presetsWithTrait:NO][(NSUInteger)indexPath.row];
        [c setSessionPersonaId:p.pid forSession:self.session];
    } else if (indexPath.section == 2) {
        // 人物性格与场景人设分开存储，互不覆盖，可同时生效
        if (indexPath.row == 0) {
            [c setSessionTraitId:nil forSession:self.session];
        } else {
            WAPersona *tp = [self presetsWithTrait:YES][(NSUInteger)indexPath.row - 1];
            [c setSessionTraitId:tp.pid forSession:self.session];
        }
    } else {
        WAPersona *p = self.customList[(NSUInteger)indexPath.row];
        [c setSessionPersonaId:p.pid forSession:self.session];
    }
    [self reloadPersonas];
    [tableView reloadData];
}

@end
