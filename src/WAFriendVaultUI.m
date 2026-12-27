// 密友功能设置页 + 好友/群聊多选选择器（对齐 MiYou 密友体验）
#import "WAFriendVaultUI.h"
#import "WAFriendVault.h"
#import "WAConfig.h"
#import "WAConceal.h"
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

@interface WACallSettingsViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSArray<NSString *> *sectionFooters;
@end

@interface WAFakeSettingsViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSArray<NSString *> *sectionFooters;
@end

@interface WAGestureSettingsViewController : UITableViewController
@property (nonatomic, strong) NSArray<NSArray<NSDictionary *> *> *sections;
@property (nonatomic, strong) NSArray<NSString *> *sectionTitles;
@property (nonatomic, strong) NSArray<NSString *> *sectionFooters;
@end

static char kWAFriendVaultSwKey;

static NSString *WANotifyModeName(NSInteger m) {
    if (m == WAVaultNotifyDrop) return @"完全拦截";
    if (m == WAVaultNotifyFake) return @"伪装提醒";
    return @"原生提醒";
}

static NSString *WAMsgSummary(WAConfig *c) {
    if (c.vaultNotifyForeground == WAVaultNotifyDrop && c.vaultNotifyFakeBackground == WAVaultNotifyDrop && c.vaultNotifyBackground == WAVaultNotifyDrop) return @"不显示";
    if (c.vaultNotifyForeground == WAVaultNotifyFake && c.vaultNotifyFakeBackground == WAVaultNotifyFake && c.vaultNotifyBackground == WAVaultNotifyFake) return @"伪装信息";
    if (c.vaultNotifyForeground == WAVaultNotifyNative && c.vaultNotifyFakeBackground == WAVaultNotifyNative && c.vaultNotifyBackground == WAVaultNotifyNative) return @"正常显示";
    return @"自定义";
}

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

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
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

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title on:(BOOL)on {
    return @{@"k": key, @"type": type, @"t": title, @"on": @(on)};
}

- (void)buildModel {
    WAConfig *c = WAConfig.shared;
    self.sectionTitles = @[@"密友设置", @"隐藏会话", @"伪装与手势", @"音视频通话"];
    self.sectionFooters = @[
        @"开启密友后：密友/密群列表中的聊天从微信首页隐藏，密友好友从通讯录隐藏，密友来信按「伪装设置」拦截或伪装。密友只隐藏、不置顶，聊天记录保留。\n在微信搜索框输入「解锁密码」可临时显示密友会话与好友；摇一摇手机或离开微信后自动重新隐藏。",
        @"隐藏会话列表是额外的独立隐藏列表；点击「恢复全部隐藏会话」可一次性恢复显示。",
        @"伪装设置：分别设置前台 / 离开前台 10 秒内 / 后台时的密友消息通知处理方式。\n手势与触发：Face ID 校验、摇一摇隐藏、离开前台重新隐藏。",
        @"仅对密友生效：密友/密群/隐藏会话中的联系人呼入语音或视频通话时，响铃指定秒数后自动挂断，并可设置挂断后延时自动回复。临时解锁密友期间不自动挂断。"
    ];
    self.sections = @[
        @[
            [self row:@"vaultEnabled" type:@"sw" title:@"开启密友" on:c.vaultEnabled],
            [self row:@"favList" type:@"val" title:@"密友列表"],
            [self row:@"favGroups" type:@"val" title:@"密群列表"],
            [self row:@"pwd" type:@"val" title:@"解锁密码"]
        ],
        @[
            [self row:@"hiddenList" type:@"val" title:@"隐藏会话列表"],
            [self row:@"restoreHidden" type:@"val" title:@"恢复全部隐藏会话"]
        ],
        @[
            [self row:@"fakePage" type:@"val" title:@"伪装设置"],
            [self row:@"gesturePage" type:@"val" title:@"手势与触发"]
        ],
        @[
            [self row:@"callPage" type:@"val" title:@"通话与挂断"]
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
    if ([k isEqualToString:@"fakePage"]) return WAMsgSummary(c);
    if ([k isEqualToString:@"gesturePage"]) {
        return [NSString stringWithFormat:@"Face ID:%@ · 摇一摇:%@ · 离前台:%@",
                c.vaultFaceID ? @"开" : @"关", c.vaultShakeHide ? @"开" : @"关", c.vaultHideOnResign ? @"开" : @"关"];
    }
    if ([k isEqualToString:@"callPage"]) {
        if (!c.vaultCallHangupEnabled) return @"未开启";
        return [NSString stringWithFormat:@"自动挂断:%ld秒 · 挂断回复:%@",
                (long)c.vaultCallHangupDelay, c.vaultCallAutoReplyEnabled ? @"开" : @"关"];
    }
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
        sw.on = [row[@"on"] boolValue];
        sw.onTintColor = [UIColor systemGreenColor];
        objc_setAssociatedObject(sw, &kWAFriendVaultSwKey, k, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(swChanged:) forControlEvents:UIControlEventValueChanged];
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

- (void)swChanged:(UISwitch *)sw {
    NSString *k = objc_getAssociatedObject(sw, &kWAFriendVaultSwKey);
    if (!k.length) return;
    WAConfig *c = WAConfig.shared;
    BOOL on = sw.isOn;
    if ([k isEqualToString:@"vaultEnabled"]) {
        c.vaultEnabled = on;
        [c save];
        WADiagLog(@"密友·开启密友 = %d", on);
        if (on) {
            [WAConceal lockNow:@"开启密友"];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
    } else {
        if ([k isEqualToString:@"hideContacts"]) c.vaultHideContacts = on;
        else if ([k isEqualToString:@"shakeHide"]) c.vaultShakeHide = on;
        else if ([k isEqualToString:@"hideOnResign"]) c.vaultHideOnResign = on;
        else if ([k isEqualToString:@"faceID"]) c.vaultFaceID = on;
        [c save];
        WADiagLog(@"密友·设置 %@ = %d", k, on);
        [WAFriendVault invalidateHiddenCache];
        dispatch_async(dispatch_get_main_queue(), ^{ [WAFriendVault refreshMainSessionList]; });
    }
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
                                                               message:@"在微信搜索框输入此密码可临时显示密友会话和好友；进入本页也需要输入。留空表示不设置。请牢记密码，忘记无法找回。"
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
    if ([k isEqualToString:@"fakePage"]) {
        [self.navigationController pushViewController:[[WAFakeSettingsViewController alloc] init] animated:YES];
        return;
    }
    if ([k isEqualToString:@"gesturePage"]) {
        [self.navigationController pushViewController:[[WAGestureSettingsViewController alloc] init] animated:YES];
        return;
    }
    if ([k isEqualToString:@"callPage"]) {
        [self.navigationController pushViewController:[[WACallSettingsViewController alloc] init] animated:YES];
        return;
    }
}

@end

#pragma mark - 伪装设置


@implementation WAFakeSettingsViewController

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"伪装设置";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    [self buildModel];
    [self.tableView reloadData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self buildModel];
    [self.tableView reloadData];
}

- (NSDictionary *)row:(NSString *)key title:(NSString *)title {
    return @{@"k": key, @"t": title};
}

- (void)buildModel {
    WAConfig *c = WAConfig.shared;
    self.sectionTitles = @[@"密友消息", @"通知伪装", @"伪装样式"];
    self.sectionFooters = @[
        @"设置密友列表联系人发来的消息和通知如何处理：不显示（通知直接拦截）、伪装信息（改为伪装样式内容）、正常显示（不处理）。",
        @"前台通知：微信在前台时。\n伪后台通知：微信刚离开前台 10 秒内；后台通知：其余后台/锁屏状态。分别可选「完全拦截」「伪装提醒」「原生提醒」。",
        @"选择「伪装提醒」时通知显示的标题与内容。"
    ];
    self.sections = @[
        @[ [self row:@"msgMode" title:@"密友消息"] ],
        @[
            [self row:@"fgMode" title:@"前台通知"],
            [self row:@"fakeBgMode" title:@"伪后台通知"],
            [self row:@"bgMode" title:@"后台通知"]
        ],
        @[
            [self row:@"fakeStyle" title:@"伪装样式"],
            [self row:@"fakeTitle" title:@"伪装标题"],
            [self row:@"fakeBody" title:@"伪装内容"]
        ]
    ];
}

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
    if ([k isEqualToString:@"msgMode"]) return WAMsgSummary(c);
    if ([k isEqualToString:@"fgMode"]) return WANotifyModeName(c.vaultNotifyForeground);
    if ([k isEqualToString:@"fakeBgMode"]) return WANotifyModeName(c.vaultNotifyFakeBackground);
    if ([k isEqualToString:@"bgMode"]) return WANotifyModeName(c.vaultNotifyBackground);
    if ([k isEqualToString:@"fakeStyle"]) {
        if ([c.vaultFakeTitle isEqualToString:@"微信团队"]) return @"微信团队";
        if ([c.vaultFakeTitle isEqualToString:@"服务通知"]) return @"服务通知";
        return @"自定义";
    }
    if ([k isEqualToString:@"fakeTitle"]) return c.vaultFakeTitle.length ? c.vaultFakeTitle : @"未设置";
    if ([k isEqualToString:@"fakeBody"]) return c.vaultFakeBody.length ? c.vaultFakeBody : @"未设置";
    return @"";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    NSString *v = [self valueForRow:row];
    if (@available(iOS 14.0, *)) {
        UIListContentConfiguration *content = [UIListContentConfiguration valueCellConfiguration];
        content.text = row[@"t"];
        content.secondaryText = v.length ? v : nil;
        [cell setContentConfiguration:content];
    } else {
        cell.textLabel.text = row[@"t"];
        cell.detailTextLabel.text = v;
    }
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)chooseNotifyModeForTitle:(NSString *)title current:(NSInteger)cur apply:(void (^)(NSInteger mode))apply {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSString *> *names = @[@"完全拦截", @"伪装提醒", @"原生提醒"];
    for (NSInteger i = 0; i < 3; i++) {
        NSString *mark = (i == cur) ? [NSString stringWithFormat:@"✓ %@", names[(NSUInteger)i]] : names[(NSUInteger)i];
        [ac addAction:[UIAlertAction actionWithTitle:mark style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            apply(i);
            [WAConfig.shared save];
            WADiagLog(@"密友·%@ = %@", title, names[(NSUInteger)i]);
            [self buildModel];
            [self.tableView reloadData];
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)editFieldTitle:(NSString *)title value:(NSString *)value save:(void (^)(NSString *text))save {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.text = value; tf.placeholder = title; }];
    __weak UIAlertController *wac = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        save(wac.textFields.firstObject.text ?: @"");
        [WAConfig.shared save];
        [self buildModel];
        [self.tableView reloadData];
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"msgMode"]) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"密友消息" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        NSArray<NSString *> *names = @[@"不显示", @"伪装信息", @"正常显示"];
        for (NSInteger i = 0; i < 3; i++) {
            [ac addAction:[UIAlertAction actionWithTitle:names[(NSUInteger)i] style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
                NSInteger mode = (i == 0) ? WAVaultNotifyDrop : (i == 1 ? WAVaultNotifyFake : WAVaultNotifyNative);
                c.vaultNotifyForeground = mode;
                c.vaultNotifyFakeBackground = mode;
                c.vaultNotifyBackground = mode;
                [c save];
                WADiagLog(@"密友·密友消息模式 = %@", names[(NSUInteger)i]);
                [self buildModel];
                [self.tableView reloadData];
            }]];
        }
        [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
        return;
    }
    if ([k isEqualToString:@"fgMode"]) {
        [self chooseNotifyModeForTitle:@"前台通知" current:c.vaultNotifyForeground apply:^(NSInteger m) { c.vaultNotifyForeground = m; }];
        return;
    }
    if ([k isEqualToString:@"fakeBgMode"]) {
        [self chooseNotifyModeForTitle:@"伪后台通知" current:c.vaultNotifyFakeBackground apply:^(NSInteger m) { c.vaultNotifyFakeBackground = m; }];
        return;
    }
    if ([k isEqualToString:@"bgMode"]) {
        [self chooseNotifyModeForTitle:@"后台通知" current:c.vaultNotifyBackground apply:^(NSInteger m) { c.vaultNotifyBackground = m; }];
        return;
    }
    if ([k isEqualToString:@"fakeStyle"]) {
        UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"伪装样式" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
        [ac addAction:[UIAlertAction actionWithTitle:@"微信团队" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            c.vaultFakeTitle = @"微信团队"; c.vaultFakeBody = @"你有一条新消息"; [c save];
            [self buildModel]; [self.tableView reloadData];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"服务通知" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            c.vaultFakeTitle = @"服务通知"; c.vaultFakeBody = @"你收到一条新通知"; [c save];
            [self buildModel]; [self.tableView reloadData];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"自定义" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            [self editFieldTitle:@"伪装标题" value:c.vaultFakeTitle save:^(NSString *t) { c.vaultFakeTitle = t; }];
        }]];
        [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:ac animated:YES completion:nil];
        return;
    }
    if ([k isEqualToString:@"fakeTitle"]) {
        [self editFieldTitle:@"伪装标题" value:c.vaultFakeTitle save:^(NSString *t) { c.vaultFakeTitle = t; }];
        return;
    }
    if ([k isEqualToString:@"fakeBody"]) {
        [self editFieldTitle:@"伪装内容" value:c.vaultFakeBody save:^(NSString *t) { c.vaultFakeBody = t; }];
        return;
    }
}

@end

#pragma mark - 手势与触发


@implementation WAGestureSettingsViewController

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"手势与触发";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    [self buildModel];
    [self.tableView reloadData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self buildModel];
    [self.tableView reloadData];
}

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title on:(BOOL)on {
    return @{@"k": key, @"type": type, @"t": title, @"on": @(on)};
}

- (void)buildModel {
    WAConfig *c = WAConfig.shared;
    self.sectionTitles = @[@"手势", @"触发设置"];
    self.sectionFooters = @[
        @"开启 Face ID 后，在搜索框输入解锁密码临时显示密友列表前需通过面容 ID 验证（微信未声明面容权限时自动跳过）。",
        @"摇一摇：在微信里摇动手机立即重新隐藏全部密友会话与好友。\n微信离开前台：切换应用、锁屏或微信暂时失去前台时自动重新隐藏。"
    ];
    self.sections = @[
        @[
            [self row:@"faceID" type:@"sw" title:@"Face ID" on:c.vaultFaceID]
        ],
        @[
            [self row:@"shakeHide" type:@"sw" title:@"摇一摇" on:c.vaultShakeHide],
            [self row:@"hideOnResign" type:@"sw" title:@"微信离开前台" on:c.vaultHideOnResign]
        ]
    ];
}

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

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    cell.textLabel.text = row[@"t"];
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    if ([row[@"type"] isEqualToString:@"sw"]) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [row[@"on"] boolValue];
        sw.onTintColor = [UIColor systemGreenColor];
        objc_setAssociatedObject(sw, &kWAFriendVaultSwKey, k, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(swChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    return cell;
}

- (void)swChanged:(UISwitch *)sw {
    NSString *k = objc_getAssociatedObject(sw, &kWAFriendVaultSwKey);
    WAConfig *c = WAConfig.shared;
    BOOL on = sw.isOn;
    if ([k isEqualToString:@"faceID"]) c.vaultFaceID = on;
    else if ([k isEqualToString:@"shakeHide"]) c.vaultShakeHide = on;
    else if ([k isEqualToString:@"hideOnResign"]) c.vaultHideOnResign = on;
    [c save];
    WADiagLog(@"密友·设置 %@ = %d", k, on);
}

@end


#pragma mark - 音视频通话（自动挂断与挂断回复）

@implementation WACallSettingsViewController

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"通话与挂断";
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    [self buildModel];
    [self.tableView reloadData];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self buildModel];
    [self.tableView reloadData];
}

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title {
    return @{@"k": key, @"type": type, @"t": title};
}

- (NSDictionary *)row:(NSString *)key type:(NSString *)type title:(NSString *)title on:(BOOL)on {
    return @{@"k": key, @"type": type, @"t": title, @"on": @(on)};
}

- (NSString *)delayText:(NSInteger)sec {
    if (sec <= 0) return @"立即（0 秒）";
    return [NSString stringWithFormat:@"%ld 秒", (long)sec];
}

- (void)buildModel {
    WAConfig *c = WAConfig.shared;
    self.sectionTitles = @[@"自动挂断", @"挂断后自动回复"];
    self.sectionFooters = @[
        @"仅对密友生效：密友列表中的联系人呼入语音/视频通话时，响铃指定秒数后自动挂断（不接听）。\n临时解锁密友期间不自动挂断。",
        @"自动挂断密友通话后，延时向对方发送一条文字回复；回复内容留空则不发送。"
    ];
    self.sections = @[
        @[
            [self row:@"hangupEnabled" type:@"sw" title:@"自动挂断音视频来电" on:c.vaultCallHangupEnabled],
            [self row:@"hangupDelay" type:@"val" title:@"延时挂断"]
        ],
        @[
            [self row:@"replyEnabled" type:@"sw" title:@"挂断后自动回复" on:c.vaultCallAutoReplyEnabled],
            [self row:@"replyDelay" type:@"val" title:@"自动回复延时"],
            [self row:@"replyText" type:@"val" title:@"挂断回复内容"]
        ]
    ];
}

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
    if ([k isEqualToString:@"hangupDelay"]) return [self delayText:c.vaultCallHangupDelay];
    if ([k isEqualToString:@"replyDelay"]) return [self delayText:c.vaultCallReplyDelay];
    if ([k isEqualToString:@"replyText"]) {
        return c.vaultCallReplyText.length ? c.vaultCallReplyText : @"未设置";
    }
    return @"";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    cell.textLabel.text = row[@"t"];
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightRegular];
    if ([row[@"type"] isEqualToString:@"sw"]) {
        UISwitch *sw = [[UISwitch alloc] init];
        sw.on = [row[@"on"] boolValue];
        sw.onTintColor = [UIColor systemGreenColor];
        objc_setAssociatedObject(sw, &kWAFriendVaultSwKey, k, OBJC_ASSOCIATION_COPY_NONATOMIC);
        [sw addTarget:self action:@selector(swChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = sw;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    cell.detailTextLabel.text = [self valueForRow:row];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)swChanged:(UISwitch *)sw {
    NSString *k = objc_getAssociatedObject(sw, &kWAFriendVaultSwKey);
    if (!k.length) return;
    WAConfig *c = WAConfig.shared;
    BOOL on = sw.isOn;
    if ([k isEqualToString:@"hangupEnabled"]) c.vaultCallHangupEnabled = on;
    else if ([k isEqualToString:@"replyEnabled"]) c.vaultCallAutoReplyEnabled = on;
    [c save];
    WADiagLog(@"密友·设置 %@ = %d", k, on);
}

- (void)chooseDelayForTitle:(NSString *)title
                    choices:(NSArray<NSNumber *> *)choices
                    current:(NSInteger)cur
                      apply:(void (^)(NSInteger sec))apply {
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:title message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    __weak typeof(self) weakSelf = self;
    for (NSNumber *n in choices) {
        NSInteger sec = n.integerValue;
        NSString *name = [self delayText:sec];
        NSString *mark = (sec == cur) ? [NSString stringWithFormat:@"✓ %@", name] : name;
        [ac addAction:[UIAlertAction actionWithTitle:mark style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            apply(sec);
            [WAConfig.shared save];
            WADiagLog(@"密友·设置 %@ = %ld 秒", title, (long)sec);
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf buildModel];
                [weakSelf.tableView reloadData];
            });
        }]];
    }
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)editReplyText {
    WAConfig *c = WAConfig.shared;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"挂断回复内容"
                                                               message:@"自动挂断密友通话后向对方发送的文字；留空表示不发送。"
                                                        preferredStyle:UIAlertControllerStyleAlert];
    [ac addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = c.vaultCallReplyText;
        tf.placeholder = @"例如：我现在不方便接听，稍后回复你";
    }];
    __weak typeof(self) weakSelf = self;
    __weak UIAlertController *weakAC = ac;
    [ac addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [ac addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *t = weakAC.textFields.firstObject.text ?: @"";
        t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        c.vaultCallReplyText = t;
        [c save];
        WADiagLog(@"密友·挂断回复内容已更新: %@", t.length ? t : @"(空)");
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf buildModel];
            [weakSelf.tableView reloadData];
        });
    }]];
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *row = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *k = row[@"k"];
    WAConfig *c = WAConfig.shared;
    if ([k isEqualToString:@"hangupDelay"]) {
        [self chooseDelayForTitle:@"延时挂断"
                          choices:@[@0, @1, @2, @3, @5, @8, @10]
                          current:c.vaultCallHangupDelay
                            apply:^(NSInteger sec) { c.vaultCallHangupDelay = sec; }];
        return;
    }
    if ([k isEqualToString:@"replyDelay"]) {
        [self chooseDelayForTitle:@"自动回复延时"
                          choices:@[@0, @1, @2, @3, @5, @8, @10, @15, @30]
                          current:c.vaultCallReplyDelay
                            apply:^(NSInteger sec) { c.vaultCallReplyDelay = sec; }];
        return;
    }
    if ([k isEqualToString:@"replyText"]) {
        [self editReplyText];
        return;
    }
}

@end
