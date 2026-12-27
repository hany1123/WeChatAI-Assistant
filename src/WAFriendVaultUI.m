// 密友功能设置页 + 好友/群聊多选选择器（对齐 MiYou 密友体验）
#import "WAFriendVaultUI.h"
#import "WAFriendVault.h"
#import "WAConfig.h"
#import <UIKit/UIKit.h>

#pragma mark - 头像加载（带内存缓存）

@interface WAAvatarCache : NSObject
+ (instancetype)shared;
- (UIImage *)cachedImageForURL:(NSString *)url;
- (void)loadImageForURL:(NSString *)url completion:(void (^)(UIImage *image))completion;
@end

@implementation WAAvatarCache {
    NSCache<NSString *, UIImage *> *_cache;
    NSMutableSet<NSString *> *_pending;
}

+ (instancetype)shared {
    static WAAvatarCache *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[WAAvatarCache alloc] init]; });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _cache = [[NSCache alloc] init];
        _cache.countLimit = 300;
        _pending = [NSMutableSet set];
    }
    return self;
}

- (UIImage *)cachedImageForURL:(NSString *)url {
    if (!url.length) return nil;
    @synchronized (self) {
        return [_cache objectForKey:url];
    }
}

- (void)loadImageForURL:(NSString *)url completion:(void (^)(UIImage *))completion {
    if (!url.length) { if (completion) completion(nil); return; }
    UIImage *cached = [self cachedImageForURL:url];
    if (cached) { if (completion) completion(cached); return; }
    @synchronized (self) {
        if ([_pending containsObject:url] || _pending.count > 16) return;
        [_pending addObject:url];
    }
    NSString *fixed = url;
    if ([fixed hasPrefix:@"http://"]) fixed = [@"https://" stringByAppendingString:[fixed substringFromIndex:7]];
    NSURL *u = [NSURL URLWithString:fixed];
    if (!u || !u.host.length) {
        @synchronized (self) { [_pending removeObject:url]; }
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u
                                                       cachePolicy:NSURLRequestReturnCacheDataElseLoad
                                                   timeoutInterval:12.0];
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            UIImage *img = nil;
            if (data.length && !error) {
                @try { img = [UIImage imageWithData:data]; } @catch (NSException *e) {}
            }
            @synchronized (self) {
                [self->_pending removeObject:url];
                if (img) [self->_cache setObject:img forKey:url];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(img);
            });
        }];
    [task resume];
}
@end

#pragma mark - 联系人选择单元格

@interface WAContactCell : UITableViewCell
@property (nonatomic, strong) UIView *circleView;
@property (nonatomic, strong) UILabel *checkLabel;
@property (nonatomic, strong) UIImageView *avatarView;
@property (nonatomic, strong) UILabel *initialLabel;
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, copy) NSString *itemId;
- (void)configureWithItem:(NSDictionary *)item selected:(BOOL)selected;
@end

@implementation WAContactCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (self = [super initWithStyle:style reuseIdentifier:reuseIdentifier]) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        CGFloat h = 62;
        _circleView = [[UIView alloc] initWithFrame:CGRectMake(16, (h - 22) / 2.0, 22, 22)];
        _circleView.layer.cornerRadius = 11;
        _circleView.layer.borderWidth = 1.5;
        _circleView.userInteractionEnabled = NO;
        _checkLabel = [[UILabel alloc] initWithFrame:_circleView.bounds];
        _checkLabel.text = @"✓";
        _checkLabel.textAlignment = NSTextAlignmentCenter;
        _checkLabel.font = [UIFont boldSystemFontOfSize:14];
        _checkLabel.textColor = [UIColor whiteColor];
        _checkLabel.userInteractionEnabled = NO;
        [_circleView addSubview:_checkLabel];
        [self.contentView addSubview:_circleView];

        _avatarView = [[UIImageView alloc] initWithFrame:CGRectMake(52, 11, 42, 42)];
        _avatarView.layer.cornerRadius = 6;
        _avatarView.clipsToBounds = YES;
        _avatarView.contentMode = UIViewContentModeScaleAspectFill;
        _avatarView.backgroundColor = [UIColor systemGray5Color];
        [self.contentView addSubview:_avatarView];
        _initialLabel = [[UILabel alloc] initWithFrame:_avatarView.bounds];
        _initialLabel.textAlignment = NSTextAlignmentCenter;
        _initialLabel.textColor = [UIColor whiteColor];
        _initialLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
        _initialLabel.userInteractionEnabled = NO;
        [_avatarView addSubview:_initialLabel];

        _nameLabel = [[UILabel alloc] initWithFrame:CGRectMake(106, 0, 200, h)];
        _nameLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
        _nameLabel.textColor = [UIColor labelColor];
        _nameLabel.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [self.contentView addSubview:_nameLabel];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.contentView.bounds.size.height;
    self.circleView.frame = CGRectMake(16, (h - 22) / 2.0, 22, 22);
    self.checkLabel.frame = self.circleView.bounds;
    self.avatarView.frame = CGRectMake(52, (h - 42) / 2.0, 42, 42);
    self.initialLabel.frame = self.avatarView.bounds;
    self.nameLabel.frame = CGRectMake(106, 0, MAX(10, self.contentView.bounds.size.width - 106 - 16), h);
}

- (UIColor *)colorForName:(NSString *)name {
    NSArray<UIColor *> *palette = @[[UIColor systemBlueColor], [UIColor systemTealColor], [UIColor systemIndigoColor],
                                    [UIColor systemOrangeColor], [UIColor systemPinkColor], [UIColor systemGreenColor],
                                    [UIColor systemPurpleColor]];
    NSUInteger idx = (NSUInteger)(name.hash & 0x7fffffffUL) % palette.count;
    return palette[idx];
}

- (void)configureWithItem:(NSDictionary *)item selected:(BOOL)selected {
    self.itemId = item[@"id"];
    NSString *name = item[@"name"] ?: item[@"id"] ?: @"";
    self.nameLabel.text = name;
    self.circleView.layer.borderColor = (selected ? [UIColor systemGreenColor] : [UIColor systemGray4Color]).CGColor;
    self.circleView.backgroundColor = selected ? [UIColor systemGreenColor] : [UIColor clearColor];
    self.checkLabel.hidden = !selected;

    NSString *url = item[@"avatar"];
    UIImage *cached = [url isKindOfClass:[NSString class]] ? [[WAAvatarCache shared] cachedImageForURL:url] : nil;
    if (cached) {
        self.avatarView.backgroundColor = [UIColor clearColor];
        self.avatarView.image = cached;
        self.initialLabel.hidden = YES;
        return;
    }
    self.avatarView.image = nil;
    self.initialLabel.hidden = NO;
    self.initialLabel.text = name.length ? [name substringToIndex:MIN((NSUInteger)1, name.length)] : @"?";
    self.avatarView.backgroundColor = [self colorForName:name];
    if ([url isKindOfClass:[NSString class]] && url.length) {
        __weak typeof(self) weakSelf = self;
        [[WAAvatarCache shared] loadImageForURL:url completion:^(UIImage *image) {
            if (image && [weakSelf.itemId isEqual:item[@"id"]]) {
                weakSelf.avatarView.backgroundColor = [UIColor clearColor];
                weakSelf.avatarView.image = image;
                weakSelf.initialLabel.hidden = YES;
            }
        }];
    }
}
@end

#pragma mark - 联系人多选选择器

@interface WAContactPickerViewController : UITableViewController <UISearchBarDelegate>
@property (nonatomic, copy) NSString *pickerTitle;
@property (nonatomic, copy) NSString *searchPlaceholder;
@property (nonatomic, strong) NSArray<NSDictionary *> *allItems;
@property (nonatomic, strong) NSMutableArray<NSString *> *selected;
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sectionItems;
@property (nonatomic, strong) NSArray<NSString *> *sectionLetters;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) UIBarButtonItem *doneButton;
@property (nonatomic, copy) void (^onDone)(NSArray<NSString *> *ids);
- (instancetype)initWithTitle:(NSString *)title
                  placeholder:(NSString *)placeholder
                        items:(NSArray<NSDictionary *> *)items
                     selected:(NSArray<NSString *> *)selected
                       onDone:(void (^)(NSArray<NSString *> *ids))onDone;
@end

@implementation WAContactPickerViewController

- (instancetype)initWithTitle:(NSString *)title
                  placeholder:(NSString *)placeholder
                        items:(NSArray<NSDictionary *> *)items
                     selected:(NSArray<NSString *> *)selected
                       onDone:(void (^)(NSArray<NSString *> *))onDone {
    if (self = [super initWithStyle:UITableViewStylePlain]) {
        _pickerTitle = [title copy];
        _searchPlaceholder = [placeholder copy];
        _onDone = [onDone copy];
        _selected = [NSMutableArray arrayWithArray:selected ?: @[]];
        NSMutableArray<NSDictionary *> *all = [NSMutableArray arrayWithArray:items ?: @[]];
        NSMutableSet<NSString *> *ids = [NSMutableSet set];
        for (NSDictionary *d in all) {
            if ([d[@"id"] isKindOfClass:[NSString class]]) [ids addObject:d[@"id"]];
        }
        for (NSString *sid in selected ?: @[]) {
            if (![sid isKindOfClass:[NSString class]] || !sid.length || [ids containsObject:sid]) continue;
            NSString *name = [WAFriendVault displayNameForSession:sid];
            if (!name.length) name = sid;
            [all addObject:@{@"id": sid, @"name": name, @"pinyin": name, @"letter": @"#",
                             @"avatar": @"", @"group": @([sid containsString:@"@chatroom"])}];
            [ids addObject:sid];
        }
        _allItems = all;
        _sectionItems = @[];
        _sectionLetters = @[];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.pickerTitle;
    self.tableView.rowHeight = 62;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 106, 0, 16);
    self.tableView.sectionIndexColor = [UIColor systemGreenColor];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;

    UISearchBar *sb = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.tableView.bounds.size.width, 56)];
    sb.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    sb.delegate = self;
    sb.placeholder = self.searchPlaceholder ?: @"搜索";
    sb.searchBarStyle = UISearchBarStyleMinimal;
    sb.backgroundImage = [[UIImage alloc] init];
    self.searchBar = sb;
    self.tableView.tableHeaderView = sb;

    self.doneButton = [[UIBarButtonItem alloc] initWithTitle:@"完成" style:UIBarButtonItemStyleDone
                                                       target:self action:@selector(onDoneTapped)];
    self.navigationItem.rightBarButtonItem = self.doneButton;
    [self rebuildSections];
    WADiagLog(@"密友·选择器打开: %@ 共 %lu 项, 已选 %lu 项", self.pickerTitle, (unsigned long)self.allItems.count, (unsigned long)self.selected.count);
}

- (void)updateDoneButton {
    self.doneButton.title = [NSString stringWithFormat:@"完成(%lu)", (unsigned long)self.selected.count];
}

- (void)onDoneTapped {
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    NSMutableSet<NSString *> *added = [NSMutableSet set];
    for (NSDictionary *item in self.allItems) {
        NSString *sid = item[@"id"];
        if ([sid isKindOfClass:[NSString class]] && [self.selected containsObject:sid] && ![added containsObject:sid]) {
            [added addObject:sid];
            [ids addObject:sid];
        }
    }
    for (NSString *sid in self.selected) {
        if (![added containsObject:sid]) { [added addObject:sid]; [ids addObject:sid]; }
    }
    if (self.onDone) self.onDone(ids);
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)rebuildSections {
    NSString *q = [self.searchBar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableArray<NSDictionary *> *filtered = [NSMutableArray array];
    for (NSDictionary *it in self.allItems) {
        if (!q.length) { [filtered addObject:it]; continue; }
        NSString *name = it[@"name"] ?: @"";
        NSString *py = it[@"pinyin"] ?: @"";
        NSString *sid = it[@"id"] ?: @"";
        if ([name rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [py rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound ||
            [sid rangeOfString:q options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [filtered addObject:it];
        }
    }
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for (NSDictionary *it in filtered) {
        NSString *l = [it[@"letter"] isKindOfClass:[NSString class]] ? it[@"letter"] : @"#";
        NSMutableArray *arr = groups[l];
        if (!arr) { arr = [NSMutableArray array]; groups[l] = arr; }
        [arr addObject:it];
    }
    NSArray<NSString *> *letters = [[groups allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if ([a isEqualToString:@"#"]) return NSOrderedDescending;
        if ([b isEqualToString:@"#"]) return NSOrderedAscending;
        return [a compare:b];
    }];
    NSMutableArray<NSArray<NSDictionary *> *> *secs = [NSMutableArray array];
    for (NSString *l in letters) [secs addObject:groups[l]];
    self.sectionLetters = letters;
    self.sectionItems = secs;
    [self.tableView reloadData];
    [self updateDoneButton];
}

#pragma mark Search

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    [self rebuildSections];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

#pragma mark Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return (NSInteger)self.sectionItems.count; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.sectionItems[(NSUInteger)section].count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section < (NSInteger)self.sectionLetters.count ? self.sectionLetters[(NSUInteger)section] : nil;
}
- (NSArray<NSString *> *)sectionIndexTitlesForTableView:(UITableView *)tableView {
    return self.sectionLetters;
}
- (NSInteger)tableView:(UITableView *)tableView sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)index {
    return index;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *rid = @"wacontactcell";
    WAContactCell *cell = [tableView dequeueReusableCellWithIdentifier:rid];
    if (!cell) cell = [[WAContactCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:rid];
    NSDictionary *item = self.sectionItems[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *sid = item[@"id"];
    [cell configureWithItem:item selected:[sid isKindOfClass:[NSString class]] && [self.selected containsObject:sid]];
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = self.sectionItems[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *sid = item[@"id"];
    if (![sid isKindOfClass:[NSString class]] || !sid.length) return;
    if ([self.selected containsObject:sid]) [self.selected removeObject:sid];
    else [self.selected addObject:sid];
    [tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
    [self updateDoneButton];
}
@end

#pragma mark - 密友功能设置页

@interface WAFriendVaultViewController ()
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSArray<NSString *> *sectionFooters;
@property (nonatomic, assign) BOOL authHandled;
@end

@implementation WAFriendVaultViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"密友功能设置";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.separatorInset = UIEdgeInsetsMake(0, 16, 0, 16);
    [self buildModel];
    [self.tableView reloadData];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.authHandled) {
        self.authHandled = YES;
        [self requirePasswordIfNeeded];
    }
}

- (void)requirePasswordIfNeeded {
    WAConfig *c = WAConfig.shared;
    if (!c.vaultPassword.length) return;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"解锁密友"
                                                               message:@"请输入解锁密码"
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.secureTextEntry = YES;
        tf.placeholder = @"解锁密码";
        tf.textAlignment = NSTextAlignmentCenter;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAC = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf.navigationController popViewControllerAnimated:YES];
        });
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"确定" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *input = weakAC.textFields.firstObject.text ?: @"";
        if ([input isEqualToString:c.vaultPassword]) {
            WADiagLog(@"密友·密码验证通过");
            return;
        }
        WADiagLog(@"密友·密码错误");
        dispatch_async(dispatch_get_main_queue(), ^{
            UIAlertController *err = [UIAlertController alertControllerWithTitle:@"密码错误"
                                                                         message:@"无法进入密友设置"
                                                                  preferredStyle:UIAlertControllerStyleAlert];
            [err addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
                [weakSelf.navigationController popViewControllerAnimated:YES];
            }]];
            [weakSelf presentViewController:err animated:YES completion:nil];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title {
    return @{@"k": key, @"type": type, @"t": title};
}

- (void)buildModel {
    self.sectionTitles = @[@"密友设置", @"隐藏会话"];
    self.sectionFooters = @[
        @"开启密友后，密友列表和密群列表中的聊天会从微信首页会话列表隐藏（只隐藏、不置顶），聊天和消息记录不受影响，仍可正常收发消息。\n解锁密码用于进入本页时验证身份，请牢记密码，忘记无法找回。",
        @"隐藏会话列表是额外的独立隐藏列表；点击「恢复全部隐藏会话」可一次性恢复显示。"
    ];
    self.sections = @[
        @[
            [self row:@"vaultEnabled" type:@"sw" title:@"开启密友"],
            [self row:@"favList" type:@"val" title:@"密友列表"],
            [self row:@"favGroups" type:@"val" title:@"密群列表"],
            [self row:@"pwd" type:@"val" title:@"解锁密码"]
        ],
        @[
            [self row:@"hiddenList" type:@"val" title:@"隐藏会话列表"],
            [self row:@"restoreHidden" type:@"val" title:@"恢复全部隐藏会话"]
        ]
    ];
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
    if ([k isEqualToString:@"favList"]) {
        NSUInteger n = c.vaultFavoriteSessions.count;
        return n ? [NSString stringWithFormat:@"已选 %lu 位好友", (unsigned long)n] : @"未选择";
    }
    if ([k isEqualToString:@"favGroups"]) {
        NSUInteger n = c.vaultFavoriteGroups.count;
        return n ? [NSString stringWithFormat:@"已选 %lu 个群聊", (unsigned long)n] : @"未选择";
    }
    if ([k isEqualToString:@"pwd"]) {
        return c.vaultPassword.length ? @"已设置" : @"未设置";
    }
    if ([k isEqualToString:@"hiddenList"]) {
        NSUInteger n = c.vaultHiddenSessions.count;
        return n ? [NSString stringWithFormat:@"已选 %lu 个会话", (unsigned long)n] : @"未选择";
    }
    if ([k isEqualToString:@"restoreHidden"]) return @"恢复";
    return @"";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    NSString *type = row[@"type"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    if ([type isEqualToString:@"sw"]) {
        cell.textLabel.text = row[@"t"];
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = WAConfig.shared.vaultEnabled;
        sw.onTintColor = [UIColor systemGreenColor];
        [sw addTarget:self action:@selector(vaultSwitchChanged:) forControlEvents:UIControlEventValueChanged];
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
        content.secondaryTextProperties.color = [k isEqualToString:@"restoreHidden"] ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
        [cell setContentConfiguration:content];
    } else {
        cell.textLabel.text = row[@"t"];
        cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
        cell.detailTextLabel.text = v;
        cell.detailTextLabel.textColor = [k isEqualToString:@"restoreHidden"] ? [UIColor systemBlueColor] : [UIColor secondaryLabelColor];
    }
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)vaultSwitchChanged:(UISwitch *)sw {
    WAConfig *c = WAConfig.shared;
    c.vaultEnabled = sw.isOn;
    [c save];
    WADiagLog(@"密友·开启密友 = %d", sw.isOn);
    dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
}

- (void)alertTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)openPickerTitle:(NSString *)title
            placeholder:(NSString *)placeholder
                  items:(NSArray<NSDictionary *> *)items
               selected:(NSArray<NSString *> *)selected
                   isFav:(BOOL)isFav
                isGroup:(BOOL)isGroup
               isHidden:(BOOL)isHidden {
    __weak typeof(self) weakSelf = self;
    WAContactPickerViewController *picker = [[WAContactPickerViewController alloc] initWithTitle:title
        placeholder:placeholder items:items selected:selected onDone:^(NSArray<NSString *> *ids) {
            WAConfig *c = WAConfig.shared;
            if (isHidden) {
                c.vaultHiddenSessions = ids;
                c.vaultHideEnabled = ids.count > 0;
                WADiagLog(@"密友·隐藏会话列表已更新: %lu 个", (unsigned long)ids.count);
            } else if (isGroup) {
                c.vaultFavoriteGroups = ids;
                WADiagLog(@"密友·密群列表已更新: %lu 个", (unsigned long)ids.count);
            } else if (isFav) {
                c.vaultFavoriteSessions = ids;
                WADiagLog(@"密友·密友列表已更新: %lu 位", (unsigned long)ids.count);
            }
            [c save];
            dispatch_async(dispatch_get_main_queue(), ^{
                [WAFriendVault refreshMainSessionList];
                [weakSelf.tableView reloadData];
            });
        }];
    [self.navigationController pushViewController:picker animated:YES];
}

- (void)editPassword {
    WAConfig *c = WAConfig.shared;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"解锁密码"
                                                               message:@"进入密友功能设置时需要输入此密码；留空表示不设置。请牢记密码，忘记无法找回。"
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.secureTextEntry = YES;
        tf.placeholder = @"解锁密码（可留空）";
        tf.text = c.vaultPassword;
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAC = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *pw = [weakAC.textFields.firstObject.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        c.vaultPassword = pw ?: @"";
        [c save];
        WADiagLog(@"密友·解锁密码已更新: %@", c.vaultPassword.length ? @"已设置" : @"已清除");
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf.tableView reloadData]; });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"favList"]) {
        [self openPickerTitle:@"选择朋友" placeholder:@"搜索" items:[WAFriendVault friendsForPicker]
                     selected:c.vaultFavoriteSessions isFav:YES isGroup:NO isHidden:NO];
        return;
    }
    if ([k isEqualToString:@"favGroups"]) {
        [self openPickerTitle:@"选择群聊" placeholder:@"搜索" items:[WAFriendVault groupsForPicker]
                     selected:c.vaultFavoriteGroups isFav:NO isGroup:YES isHidden:NO];
        return;
    }
    if ([k isEqualToString:@"hiddenList"]) {
        [self openPickerTitle:@"选择会话" placeholder:@"搜索" items:[WAFriendVault sessionsForPicker]
                     selected:c.vaultHiddenSessions isFav:NO isGroup:NO isHidden:YES];
        return;
    }
    if ([k isEqualToString:@"pwd"]) {
        [self editPassword];
        return;
    }
    if ([k isEqualToString:@"restoreHidden"]) {
        [c clearHiddenSessions];
        c.vaultHideEnabled = NO;
        [c save];
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
        [self.tableView reloadData];
        [self alertTitle:@"已恢复" message:@"已恢复全部隐藏会话"];
        return;
    }
}

@end
