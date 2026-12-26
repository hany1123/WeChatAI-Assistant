// 微信 8.0.75 聊天详情注入（对照 MiYou 实现取证；已知宿主类 ChatRoomInfoViewController / ContactInfoViewController）：
// 宿主通过 addDonotdisturbSection / addMessageToolBarSection / addChatSettingSection
// 组装 section，由 WCTableViewManager 管理（getSectionAt: / addCell:），
// 使用 WCTableViewSectionInfo 的 switchCellForSel:target:title:on: 构造开关单元格。
#import "WAChatInfoToggle.h"
#import "WAConfig.h"
#import "WAAIClient.h"
#import "WACore.h"
#import "WASheetUI.h"

static NSMutableDictionary<NSString *, NSValue *> *gOrigSectionMethods = nil;
static NSMutableDictionary<NSString *, NSValue *> *gOrigReloads = nil;
static char kWASectionInjectedKey;
static BOOL gWAInjecting = NO;

static BOOL WASessionLooksValid(NSString *s) {
    if (s.length < 6 || s.length > 128) return NO;
    if ([s containsString:@"@chatroom"]) return YES;
    if ([s hasPrefix:@"wxid_"]) return YES;
    if ([s hasPrefix:@"gh_"]) return YES;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"];
    return ([s rangeOfCharacterFromSet:[allowed invertedSet]].location == NSNotFound);
}

static BOOL WAIsViewControllerClass(Class cls) {
    Class cur = cls;
    while (cur) {
        if (cur == [UIViewController class]) return YES;
        cur = class_getSuperclass(cur);
    }
    return NO;
}

static BOOL WAHasOwnMethod(Class cls, SEL sel) {
    unsigned int cnt = 0;
    Method *ms = class_copyMethodList(cls, &cnt);
    BOOL found = NO;
    for (unsigned int i = 0; i < cnt; i++) {
        if (method_getName(ms[i]) == sel) { found = YES; break; }
    }
    free(ms);
    return found;
}

static BOOL WAOwnsClassMethod(Class cls, SEL sel) {
    unsigned int cnt = 0;
    Method *ms = class_copyMethodList(object_getClass(cls), &cnt);
    BOOL found = NO;
    for (unsigned int i = 0; i < cnt; i++) {
        if (method_getName(ms[i]) == sel) { found = YES; break; }
    }
    free(ms);
    return found;
}

static NSArray<Class> *WACandidateFactoryClasses(SEL sel) {
    // MiYou 反汇编（0x76ecb4~0x76ed20）证实：getSectionAt: 返回 section 接收 addCell:，
    // switchCellForSel:target:title:on: 由宿主 cell 工厂类自身实现。
    // 必须 WAOwnsClassMethod 仅认自身实现，排除元类继承链误选 WCColor 等无关类。
    NSMutableArray<Class> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSArray<NSString *> *known = @[
        @"WCTableViewSectionInfo", @"WCTableViewSectionManager", @"WCTableViewManager",
        @"WCTableViewCellFactory", @"MMTableViewSectionInfo", @"MMSectionInfo",
        @"WCTableViewCellData", @"MMTableViewCellFactory"
    ];
    for (NSString *name in known) {
        Class c = objc_getClass(name.UTF8String);
        if (c && WAOwnsClassMethod(c, sel) && ![seen containsObject:name]) {
            [out addObject:c];
            [seen addObject:name];
        }
    }
    int count = objc_getClassList(NULL, 0);
    if (count > 0) {
        Class *list = (Class *)malloc(sizeof(Class) * count);
        objc_getClassList(list, count);
        for (int i = 0; i < count; i++) {
            Class c = list[i];
            NSString *n = NSStringFromClass(c);
            if ([n hasPrefix:@"WA"] || [n hasPrefix:@"MiYou"] || [n hasPrefix:@"MY"] || [n hasPrefix:@"DA"]) continue;
            if ([seen containsObject:n]) continue;
            if (!WAOwnsClassMethod(c, sel)) continue;
            if ([n containsString:@"TableView"] || [n containsString:@"Section"] || [n containsString:@"Cell"]) {
                [out addObject:c];
                [seen addObject:n];
            }
        }
        free(list);
    }
    return out;
}

static id WABuildSwitchCell(id section, id vc, SEL toggleSel, NSString *title, BOOL on, Class *usedClsOut) {
    SEL sel = @selector(switchCellForSel:target:title:on:);
    // 优先：section 自身实现该实例方法
    if ([section respondsToSelector:sel]) {
        @try {
            id cell = ((id (*)(id, SEL, SEL, id, NSString *, BOOL))objc_msgSend)
                (section, sel, toggleSel, vc, title, on);
            if (cell) { if (usedClsOut) *usedClsOut = [section class]; return cell; }
        } @catch (NSException *e) {
            WADiagLog(@"section 开关 cell 构造失败: %@", e.reason);
        }
    }
    // 次选：宿主类工厂方法（仅自身实现）
    for (Class cls in WACandidateFactoryClasses(sel)) {
        @try {
            id cell = ((id (*)(id, SEL, SEL, id, NSString *, BOOL))objc_msgSend)
                (cls, sel, toggleSel, vc, title, on);
            if (cell) { if (usedClsOut) *usedClsOut = cls; return cell; }
        } @catch (NSException *e) {
            WADiagLog(@"工厂 %@ 开关 cell 构造失败: %@", NSStringFromClass(cls), e.reason);
        }
    }
    return nil;
}

static id WABuildNormalCell(id section, id vc, SEL actionSel, NSString *title, Class *usedClsOut) {
    NSArray<NSString *> *names = @[@"normalCellForSel:target:title:accessoryType:",
                                   @"normalCellForSel:target:title:rightValue:"];
    for (NSString *name in names) {
        SEL sel = NSSelectorFromString(name);
        BOOL rightValue = [name containsString:@"rightValue"];
        NSMutableArray<id> *receivers = [NSMutableArray array];
        if ([section respondsToSelector:sel]) [receivers addObject:section];
        [receivers addObjectsFromArray:WACandidateFactoryClasses(sel)];
        for (id recv in receivers) {
            @try {
                id cell = rightValue ?
                    ((id (*)(id, SEL, SEL, id, NSString *, id))objc_msgSend)(recv, sel, actionSel, vc, title, @"") :
                    ((id (*)(id, SEL, SEL, id, NSString *, NSInteger))objc_msgSend)(recv, sel, actionSel, vc, title, 1);
                if (cell) { if (usedClsOut) *usedClsOut = [recv class]; return cell; }
            } @catch (NSException *e) {}
        }
    }
    return nil;
}

static void WAScanObjectForSession(id obj, int depth, NSMutableSet *visited, NSMutableArray<NSString *> *out) {
    if (!obj || depth > 3 || out.count >= 6) return;
    if ([obj isKindOfClass:[NSString class]]) {
        if (WASessionLooksValid((NSString *)obj)) [out addObject:(NSString *)obj];
        return;
    }
    if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) WAScanObjectForSession(item, depth + 1, visited, out);
        return;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        for (id key in (NSDictionary *)obj) WAScanObjectForSession(((NSDictionary *)obj)[key], depth + 1, visited, out);
        return;
    }
    if ([obj isKindOfClass:[NSNumber class]] || [obj isKindOfClass:[NSDate class]] ||
        [obj isKindOfClass:[NSData class]] || [obj isKindOfClass:[UIView class]]) return;
    NSString *addr = [NSString stringWithFormat:@"%p", obj];
    if ([visited containsObject:addr]) return;
    [visited addObject:addr];
    unsigned int cnt = 0;
    Ivar *ivars = class_copyIvarList([obj class], &cnt);
    for (unsigned int i = 0; i < cnt; i++) {
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        if (!enc || enc[0] != '@') continue;
        id val = nil;
        @try { val = object_getIvar(obj, ivars[i]); } @catch (NSException *e) { continue; }
        WAScanObjectForSession(val, depth + 1, visited, out);
    }
    free(ivars);
}

static NSString *WAExtractSession(id vc) {
    NSArray<NSString *> *keys = @[@"m_nsChatName", @"m_nsChatRoomUserName", @"m_nsUsrName",
                                  @"m_chatName", @"m_sessionName", @"m_nsUserName", @"m_contact",
                                  @"m_chatRoomContact", @"m_chatInfo", @"m_contactInfo"];
    for (NSString *k in keys) {
        @try {
            id v = [vc valueForKey:k];
            if ([v isKindOfClass:[NSString class]] && WASessionLooksValid(v)) return v;
            if ([v isKindOfClass:[NSObject class]]) {
                NSMutableArray<NSString *> *found = [NSMutableArray array];
                WAScanObjectForSession(v, 0, [NSMutableSet set], found);
                if (found.count) return found.firstObject;
            }
        } @catch (NSException *e) {}
    }
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    WAScanObjectForSession(vc, 0, [NSMutableSet set], found);
    if (found.count) return found.firstObject;
    return WAFindCurrentChatSession();
}

static id WAExtractManager(id vc) {
    @try {
        id mgr = [vc valueForKey:@"m_tableViewManager"];
        if (mgr && [mgr respondsToSelector:@selector(getSectionAt:)]) return mgr;
    } @catch (NSException *e) {}
    unsigned int cnt = 0;
    Ivar *ivars = class_copyIvarList([vc class], &cnt);
    id found = nil;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        if (!enc || enc[0] != '@') continue;
        id val = nil;
        @try { val = object_getIvar(vc, ivars[i]); } @catch (NSException *e) { continue; }
        if (val && [val respondsToSelector:@selector(getSectionAt:)]) { found = val; break; }
    }
    free(ivars);
    return found;
}

static id WAExtractSectionFromManager(id mgr) {
    if (!mgr) return nil;
    for (NSInteger i = 0; i < 8; i++) {
        id sec = nil;
        @try {
            sec = ((id (*)(id, SEL, NSInteger))objc_msgSend)(mgr, @selector(getSectionAt:), i);
        } @catch (NSException *e) { break; }
        if (sec && [sec respondsToSelector:@selector(addCell:)]) return sec;
    }
    return nil;
}

static id WAExtractExistingSection(id tableViewInfo) {
    if (!tableViewInfo) return nil;
    unsigned int cnt = 0;
    Ivar *ivars = class_copyIvarList([tableViewInfo class], &cnt);
    id found = nil;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        if (enc && enc[0] == '@') {
            id val = nil;
            @try { val = object_getIvar(tableViewInfo, ivars[i]); } @catch (NSException *e) { continue; }
            if ([val isKindOfClass:[NSArray class]] && [(NSArray *)val count] > 0) {
                for (id item in (NSArray *)val) {
                    if (item && [item respondsToSelector:@selector(addCell:)]) { found = item; break; }
                }
            }
            if (found) break;
        }
    }
    free(ivars);
    return found;
}

static void WAToggleAIAssistant(id self, SEL _cmd, uintptr_t arg) {
    BOOL on = NO;
    if (arg == 0 || arg == 1) {
        on = (BOOL)arg;
    } else {
        id obj = (__bridge id)(void *)arg;
        if ([obj isKindOfClass:[NSNumber class]]) on = [obj boolValue];
        else if ([obj isKindOfClass:[UISwitch class]]) on = [(UISwitch *)obj isOn];
        else on = YES;
    }
    NSString *session = WAExtractSession(self);
    WADiagLog(@"聊天详情开关触发: on=%d session=%@", on, session ?: @"nil");
    if (session.length) {
        [[WAConfig shared] setSessionEnabled:session enabled:on];
    }
}

static void WARunConnectionTest(id self, SEL _cmd) {
    UIViewController *vc = [self isKindOfClass:[UIViewController class]] ? (UIViewController *)self : nil;
    if (!vc) return;
    WASheetAction *close = [[WASheetAction alloc] initWithTitle:@"好" primary:YES handler:nil];
    WAFluidSheetViewController *sheet = [[WAFluidSheetViewController alloc] initWithTitle:@"API 连通测试"
        message:@"正在向当前接口发送测试请求…" textValue:nil secure:NO placeholder:nil actions:@[close]];
    [vc presentViewController:sheet animated:!UIAccessibilityIsReduceMotionEnabled() completion:nil];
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
}

static void WAAddSectionIMP(id self, SEL _cmd) {
    NSString *key = [NSString stringWithFormat:@"%@|%@", NSStringFromClass([self class]), NSStringFromSelector(_cmd)];
    NSValue *origVal = gOrigSectionMethods[key];
    if (origVal) {
        IMP orig = (IMP)[origVal pointerValue];
        if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    }
    @try { [WAChatInfoToggle injectIntoController:self]; }
    @catch (NSException *e) { WADiagLog(@"聊天详情 section 注入异常(%@): %@", NSStringFromSelector(_cmd), e.reason); }
}

static void WAChatInfoReloadIMP(id self, SEL _cmd) {
    NSString *key = NSStringFromClass([self class]);
    NSValue *origVal = gOrigReloads[key];
    if (origVal) {
        IMP orig = (IMP)[origVal pointerValue];
        if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    }
    @try { [WAChatInfoToggle injectIntoController:self]; }
    @catch (NSException *e) { WADiagLog(@"聊天详情 reload 注入异常(%@): %@", key, e.reason); }
}

static void WAInstallChatInfoHooks(void) {
    gOrigSectionMethods = [NSMutableDictionary dictionary];
    gOrigReloads = [NSMutableDictionary dictionary];
    NSArray<NSString *> *sectionSels = @[@"addDonotdisturbSection", @"addMessageToolBarSection",
                                         @"addChatSettingSection"];
    SEL reloadSel = @selector(reloadTableData);
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class *list = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(list, count);
    int installed = 0;
    for (int i = 0; i < count; i++) {
        Class cls = list[i];
        NSString *name = NSStringFromClass(cls);
        if ([name hasPrefix:@"WA"] || [name hasPrefix:@"MiYou"] || [name hasPrefix:@"MY"] || [name hasPrefix:@"DA"]) continue;
        if (!WAIsViewControllerClass(cls)) continue;
        if (!class_getInstanceVariable(cls, "m_tableViewManager")) continue;
        for (NSString *selName in sectionSels) {
            SEL sel = NSSelectorFromString(selName);
            if (!WAHasOwnMethod(cls, sel)) continue;
            Method m = class_getInstanceMethod(cls, sel);
            const char *enc = method_getTypeEncoding(m);
            if (!enc || strncmp(enc, "v@:", 3) != 0) continue;
            IMP orig = method_getImplementation(m);
            if (!orig || orig == (IMP)WAAddSectionIMP) continue;
            NSString *key = [NSString stringWithFormat:@"%@|%@", name, selName];
            gOrigSectionMethods[key] = [NSValue valueWithPointer:orig];
            class_replaceMethod(cls, sel, (IMP)WAAddSectionIMP, enc);
            installed++;
            WADiagLog(@"hook 聊天详情 section 方法: %@ %@", name, selName);
        }
        if (WAHasOwnMethod(cls, reloadSel) && class_getInstanceVariable(cls, "m_tableViewInfo")) {
            Method m = class_getInstanceMethod(cls, reloadSel);
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && strncmp(enc, "v@:", 3) == 0 && orig && orig != (IMP)WAChatInfoReloadIMP) {
                gOrigReloads[name] = [NSValue valueWithPointer:orig];
                class_replaceMethod(cls, reloadSel, (IMP)WAChatInfoReloadIMP, enc);
                WADiagLog(@"hook 聊天详情 reloadTableData: %@", name);
            }
        }
    }
    free(list);
    WADiagLog(@"聊天详情 hook 安装完成: %d 个 section 方法", installed);
}

@implementation WAChatInfoToggle

+ (void)install {
    WAInstallChatInfoHooks();
}

+ (void)injectIntoController:(id)vc {
    if (gWAInjecting) return;  // 防止 reloadData 触发重入导致栈溢出
    if (!vc || ![vc isKindOfClass:[UIViewController class]]) return;
    NSString *session = WAExtractSession(vc);
    if (!session.length) return;

    id manager = WAExtractManager(vc);
    id section = manager ? WAExtractSectionFromManager(manager) : nil;
    NSString *path = @"WCTableViewManager";
    id tableViewInfo = nil;
    if (!section) {
        @try { tableViewInfo = [vc valueForKey:@"m_tableViewInfo"]; } @catch (NSException *e) {}
        section = WAExtractExistingSection(tableViewInfo);
        path = @"m_tableViewInfo";
    }
    if (!section) {
        WADiagLog(@"聊天详情跳过(无可用 section): %@", NSStringFromClass([vc class]));
        return;
    }
    if (objc_getAssociatedObject(section, &kWASectionInjectedKey)) return;

    gWAInjecting = YES;
    NSInteger inserted = 0;
    @try {
        Class cls = [vc class];
        SEL toggleSel = @selector(waToggleAIAssistant:);
        SEL testSel = @selector(waRunAIConnectionTest);
        if (!class_getInstanceMethod(cls, toggleSel)) class_addMethod(cls, toggleSel, (IMP)WAToggleAIAssistant, "v@:Q");
        if (!class_getInstanceMethod(cls, testSel)) class_addMethod(cls, testSel, (IMP)WARunConnectionTest, "v@:");

        // 仅插入宿主工厂生成的 cell；原生 UITableViewCell 与宿主 cellData 类型不兼容，禁止塞入
        Class switchCls = Nil, normalCls = Nil;
        BOOL on = [[WAConfig shared] isSessionAllowed:session];
        id cell = WABuildSwitchCell(section, vc, toggleSel, @"启用 AI 助手", on, &switchCls);
        if (cell) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
                inserted++;
            } @catch (NSException *e) { WADiagLog(@"聊天详情开关 addCell 失败: %@", e.reason); }
        }
        id testCell = WABuildNormalCell(section, vc, testSel, @"测试 AI 接口连通性", &normalCls);
        if (testCell) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), testCell);
                inserted++;
            } @catch (NSException *e) { WADiagLog(@"聊天详情测试 cell addCell 失败: %@", e.reason); }
        }
        if (inserted > 0) {
            objc_setAssociatedObject(section, &kWASectionInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            id tableView = nil;
            if ([manager respondsToSelector:@selector(tableView)]) {
                tableView = ((id (*)(id, SEL))objc_msgSend)(manager, @selector(tableView));
            }
            if (!tableView && [tableViewInfo respondsToSelector:@selector(getTableView)]) {
                tableView = ((id (*)(id, SEL))objc_msgSend)(tableViewInfo, @selector(getTableView));
            }
            if ([tableView respondsToSelector:@selector(reloadData)]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    @try { ((void (*)(id, SEL))objc_msgSend)(tableView, @selector(reloadData)); }
                    @catch (NSException *e) { WADiagLog(@"聊天详情表格刷新异常: %@", e.reason); }
                });
            }
        }
        WADiagLog(@"聊天详情注入结果: inserted=%ld session=%@ path=%@ section=%@ switchCls=%@",
                  (long)inserted, session, path, NSStringFromClass([section class]),
                  switchCls ? NSStringFromClass(switchCls) : @"nil");
    } @catch (NSException *e) {
        WADiagLog(@"聊天详情注入异常: %@", e.reason);
    } @finally {
        gWAInjecting = NO;
    }
}

@end
