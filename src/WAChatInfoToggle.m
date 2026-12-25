// v1.3: 运行时探测宿主聊天详情类（已知 ChatRoomInfoViewController / ContactInfoViewController），
// 不再硬编码类名，避免 8.0.75 页面类覆写 reloadTableData 时漏 hook。
#import "WAChatInfoToggle.h"
#import "WAConfig.h"
#import "WAAIClient.h"
#import "WACore.h"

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

static Class WAFindClassWithSelector(SEL sel, BOOL classMethod) {
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return Nil;
    Class *list = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(list, count);
    Class found = Nil;
    for (int i = 0; i < count; i++) {
        Method m = classMethod ? class_getClassMethod(list[i], sel) : class_getInstanceMethod(list[i], sel);
        if (m) { found = list[i]; break; }
    }
    free(list);
    return found;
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
    if (!found) {
        for (NSString *k in @[@"m_sections", @"sections", @"m_sectionArr", @"m_arrSections", @"m_tableSections"]) {
            @try {
                id arr = [tableViewInfo valueForKey:k];
                if ([arr isKindOfClass:[NSArray class]]) {
                    for (id item in (NSArray *)arr) {
                        if (item && [item respondsToSelector:@selector(addCell:)]) { found = item; break; }
                    }
                }
            } @catch (NSException *e) {}
            if (found) break;
        }
    }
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
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"API 连通测试"
        message:@"正在向当前接口发送测试请求…" preferredStyle:UIAlertControllerStyleAlert];
    UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spin.frame = CGRectMake(0, 0, 24, 24);
    [spin startAnimating];
    [al.view addSubview:spin];
    [al addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [vc presentViewController:al animated:YES completion:nil];
    [[WAAIClient shared] testConnectionWithCompletion:^(BOOL ok, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [spin stopAnimating];
            [spin removeFromSuperview];
            al.title = ok ? @"连通成功" : @"连通失败";
            al.message = message;
        });
    }];
}

static void WAChatInfoReloadIMP(id self, SEL _cmd) {
    NSString *key = NSStringFromClass([self class]);
    NSValue *origVal = gOrigReloads[key];
    if (origVal) {
        IMP orig = (IMP)[origVal pointerValue];
        if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    }
    @try { [WAChatInfoToggle injectIntoController:self]; }
    @catch (NSException *e) { WADiagLog(@"聊天详情注入异常(%@): %@", key, e.reason); }
}

static void WAInstallChatInfoHooks(void) {
    gOrigReloads = [NSMutableDictionary dictionary];
    SEL sel = @selector(reloadTableData);
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return;
    Class *list = (Class *)malloc(sizeof(Class) * count);
    objc_getClassList(list, count);
    int installed = 0;
    for (int i = 0; i < count; i++) {
        Class cls = list[i];
        NSString *name = NSStringFromClass(cls);
        if (!WAIsViewControllerClass(cls)) continue;
        if (![name containsString:@"Info"] && ![name containsString:@"Detail"] && ![name containsString:@"Chat"]) continue;
        if (!class_getInstanceVariable(cls, "m_tableViewInfo")) continue;
        if (!WAHasOwnMethod(cls, sel)) continue;
        Method m = class_getInstanceMethod(cls, sel);
        IMP orig = method_getImplementation(m);
        if (!orig || orig == (IMP)WAChatInfoReloadIMP) continue;
        gOrigReloads[name] = [NSValue valueWithPointer:orig];
        class_replaceMethod(cls, sel, (IMP)WAChatInfoReloadIMP, method_getTypeEncoding(m));
        installed++;
        WADiagLog(@"hook 聊天详情类: %@", name);
    }
    free(list);
    WADiagLog(@"聊天详情 hook 安装完成: %d 个类", installed);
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

    id tableViewInfo = nil;
    @try { tableViewInfo = [vc valueForKey:@"m_tableViewInfo"]; } @catch (NSException *e) {}
    id section = WAExtractExistingSection(tableViewInfo);
    if (!section) {
        WADiagLog(@"聊天详情跳过(无可用 section): %@ session=%@", NSStringFromClass([vc class]), session);
        return;
    }
    // 标记挂在 section 对象上：宿主重建 section 后可自动重插，同一 section 不会重复插入
    if (objc_getAssociatedObject(section, &kWASectionInjectedKey)) return;
    objc_setAssociatedObject(section, &kWASectionInjectedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    Class cls = [vc class];
    SEL toggleSel = @selector(waToggleAIAssistant:);
    SEL testSel = @selector(waRunAIConnectionTest);
    if (!class_getInstanceMethod(cls, toggleSel)) {
        class_addMethod(cls, toggleSel, (IMP)WAToggleAIAssistant, "v@:Q");
    }
    if (!class_getInstanceMethod(cls, testSel)) {
        class_addMethod(cls, testSel, (IMP)WARunConnectionTest, "v@:");
    }

    @try {
        SEL switchCellSel = @selector(switchCellForSel:target:title:on:);
        SEL normalCellSel = @selector(normalCellForSel:target:title:accessoryType:);
        Class switchCls = WAFindClassWithSelector(switchCellSel, YES);
        Class normalCls = WAFindClassWithSelector(normalCellSel, YES);

        BOOL inserted = NO;
        if (switchCls) {
            BOOL on = [[WAConfig shared] isSessionAllowed:session];
            id cell = ((id (*)(id, SEL, SEL, id, NSString *, BOOL))objc_msgSend)
                (switchCls, switchCellSel, toggleSel, vc, @"启用 AI 助手", on);
            if (cell) {
                ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
                inserted = YES;
            }
        } else {
            // 降级：原生 UITableViewCell + UISwitch，保证开关始终可见
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"启用 AI 助手";
            UISwitch *sw = [[UISwitch alloc] init];
            sw.on = [[WAConfig shared] isSessionAllowed:session];
            [sw addTarget:vc action:toggleSel forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = sw;
            ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
            inserted = YES;
            WADiagLog(@"聊天详情使用降级 UISwitch 单元格");
        }
        if (normalCls) {
            id testCell = ((id (*)(id, SEL, SEL, id, NSString *, NSInteger))objc_msgSend)
                (normalCls, normalCellSel, testSel, vc, @"测试 AI 接口连通性", 1);
            if (testCell) ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), testCell);
        } else {
            UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
            cell.textLabel.text = @"测试 AI 接口连通性";
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:vc action:testSel];
            [cell addGestureRecognizer:tap];
            ((void (*)(id, SEL, id))objc_msgSend)(section, @selector(addCell:), cell);
        }
        id tableView = [tableViewInfo respondsToSelector:@selector(getTableView)] ?
            ((id (*)(id, SEL))objc_msgSend)(tableViewInfo, @selector(getTableView)) : nil;
        if ([tableView respondsToSelector:@selector(reloadData)]) {
            ((void (*)(id, SEL))objc_msgSend)(tableView, @selector(reloadData));
        }
        WADiagLog(@"聊天详情已插入: %@ session=%@ section=%@ switchCls=%@ normalCls=%@",
                  inserted ? @"成功" : @"部分", session, NSStringFromClass([section class]),
                  switchCls ? NSStringFromClass(switchCls) : @"fallback",
                  normalCls ? NSStringFromClass(normalCls) : @"fallback");
    } @catch (NSException *e) {
        WADiagLog(@"聊天详情单元格构造异常: %@", e.reason);
    }
}

@end
