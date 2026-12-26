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

static Class WAFindClassWithClassMethod(SEL sel) {
    // 优先微信 8.0.75 已知表格 section 管理器，避免命中 WCColor 等元类继承的无关类
    for (NSString *name in @[@"WCTableViewSectionManager", @"WCTableViewManager",
                             @"WCTableViewCellFactory", @"MMTableViewSectionInfo"]) {
        Class c = objc_getClass(name.UTF8String);
        if (c && class_getClassMethod(c, sel)) {
            WADiagLog(@"cell 工厂命中已知类: %@ (%@)", name, NSStringFromSelector(sel));
            return c;
        }
    }
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return Nil;
    Class *list = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(list, count);
    Class preferred = Nil, fallback = Nil;
    for (int i = 0; i < count; i++) {
        Class c = list[i];
        if (!WAOwnsClassMethod(c, sel)) continue;  // 仅自身实现，排除元类链继承
        NSString *n = NSStringFromClass(c);
        if ([n containsString:@"TableView"] || [n containsString:@"Section"] || [n containsString:@"Cell"]) {
            preferred = c;
            break;
        }
        if (!fallback) fallback = c;
    }
    free(list);
    Class chosen = preferred ?: fallback;
    WADiagLog(@"cell 工厂探测: %@ -> %@", NSStringFromSelector(sel), chosen ? NSStringFromClass(chosen) : @"nil");
    return chosen;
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
                                         @"addChatSettingSection", @"addHideFriendSection"];
    SEL reloadSel = @selector(reloadTableData);
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class *list = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(list, count);
    int installed = 0;
    for (int i = 0; i < count; i++) {
        Class cls = list[i];
        NSString *name = NSStringFromClass(cls);
        if ([name hasPrefix:@"WA"]) continue;
        // section 方法不限定类名：注入守卫（会话识别 + WCTableViewManager）保证不误伤
        for (NSString *selName in sectionSels) {
            SEL sel = NSSelectorFromString(selName);
            if (!WAHasOwnMethod(cls, sel)) continue;
            Method m = class_getInstanceMethod(cls, sel);
            IMP orig = method_getImplementation(m);
            if (!orig || orig == (IMP)WAAddSectionIMP) continue;
            NSString *key = [NSString stringWithFormat:@"%@|%@", name, selName];
            gOrigSectionMethods[key] = [NSValue valueWithPointer:orig];
            class_replaceMethod(cls, sel, (IMP)WAAddSectionIMP, method_getTypeEncoding(m));
            installed++;
            WADiagLog(@"hook 聊天详情 section 方法: %@ %@", name, selName);
        }
        if (WAIsViewControllerClass(cls) && WAHasOwnMethod(cls, reloadSel) &&
            (class_getInstanceVariable(cls, "m_tableViewManager") || class_getInstanceVariable(cls, "m_tableViewInfo"))) {
            Method m = class_getInstanceMethod(cls, reloadSel);
            IMP orig = method_getImplementation(m);
            if (orig && orig != (IMP)WAChatInfoReloadIMP) {
                gOrigReloads[name] = [NSValue valueWithPointer:orig];
                class_replaceMethod(cls, reloadSel, (IMP)WAChatInfoReloadIMP, method_getTypeEncoding(m));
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
    if (!vc || ![vc isKindOfClass:[UIViewController class]]) return;
    NSString *session = WAExtractSession(vc);
    if (!session.length) {
        WADiagLog(@"聊天详情跳过(未提取到会话): %@", NSStringFromClass([vc class]));
        return;
    }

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
        WADiagLog(@"聊天详情跳过(无可用 section): %@ session=%@", NSStringFromClass([vc class]), session);
        return;
    }
    if (objc_getAssociatedObject(section, &kWASectionInjectedKey)) return;
    objc_setAssociatedObject(section, &kWASectionInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    Class cls = [vc class];
    SEL toggleSel = @selector(waToggleAIAssistant:);
    SEL testSel = @selector(waRunAIConnectionTest);
    if (!class_getInstanceMethod(cls, toggleSel)) class_addMethod(cls, toggleSel, (IMP)WAToggleAIAssistant, "v@:Q");
    if (!class_getInstanceMethod(cls, testSel)) class_addMethod(cls, testSel, (IMP)WARunConnectionTest, "v@:");

    @try {
        SEL switchCellSel = @selector(switchCellForSel:target:title:on:);
        SEL normalCellSel = @selector(normalCellForSel:target:title:accessoryType:);
        Class switchCls = WAFindClassWithClassMethod(switchCellSel);
        Class normalCls = WAFindClassWithClassMethod(normalCellSel);
        BOOL switchDone = NO;
        if (switchCls) {
            @try {
                BOOL on = [[WAConfig shared] isSessionAllowed:session];
                id cell = ((id (*)(id, SEL, SEL, id, NSString *, BOOL))objc_msgSend)
                    (switchCls, switchCellSel, toggleSel, vc, @"启用 AI 助手", on);
                if (cell) {
                    ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
                    switchDone = YES;
                }
            } @catch (NSException *e) {
                WADiagLog(@"宿主开关 cell 构造失败，降级原生: %@", e.reason);
            }
        }
        if (!switchDone) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"启用 AI 助手";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [[WAConfig shared] isSessionAllowed:session];
            [sw addTarget:vc action:toggleSel forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
            WADiagLog(@"聊天详情使用降级 UISwitch 单元格");
        }
        BOOL testDone = NO;
        if (normalCls) {
            @try {
                id testCell = ((id (*)(id, SEL, SEL, id, NSString *, NSInteger))objc_msgSend)
                    (normalCls, normalCellSel, testSel, vc, @"测试 AI 接口连通性", 1);
                if (testCell) {
                    ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), testCell);
                    testDone = YES;
                }
            } @catch (NSException *e) {
                WADiagLog(@"宿主测试 cell 构造失败，降级原生: %@", e.reason);
            }
        }
        if (!testDone) {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"测试 AI 接口连通性";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:vc action:testSel];
            [cell addGestureRecognizer:tap];
            ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
        }
        id tableView = nil;
        if ([manager respondsToSelector:@selector(tableView)]) {
            tableView = ((id (*)(id, SEL))objc_msgSend)(manager, @selector(tableView));
        }
        if (!tableView && [tableViewInfo respondsToSelector:@selector(getTableView)]) {
            tableView = ((id (*)(id, SEL))objc_msgSend)(tableViewInfo, @selector(getTableView));
        }
        if ([tableView respondsToSelector:@selector(reloadData)]) {
            ((void (*)(id, SEL))objc_msgSend)(tableView, @selector(reloadData));
        }
        WADiagLog(@"聊天详情已插入: session=%@ path=%@ section=%@ switchCls=%@",
                  session, path, NSStringFromClass([section class]),
                  switchCls ? NSStringFromClass(switchCls) : @"fallback");
    } @catch (NSException *e) {
        WADiagLog(@"聊天详情单元格构造异常: %@", e.reason);
    }
}

@end
