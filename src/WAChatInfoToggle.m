#import "WAChatInfoToggle.h"
#import "WAConfig.h"
#import "WAAIClient.h"
#import "WACore.h"

static IMP gOrigRoomReload = NULL;
static IMP gOrigContactReload = NULL;
static char kWAChatInfoInjectedKey;

static Class WAFindClassWithClassMethod(SEL sel) {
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

static NSString *WAExtractSession(id vc) {
    NSArray<NSString *> *keys = @[@"m_nsChatName", @"m_nsChatRoomUserName", @"m_nsUsrName",
                                  @"m_chatName", @"m_sessionName", @"m_nsUserName"];
    for (NSString *k in keys) {
        @try {
            id v = [vc valueForKey:k];
            if ([v isKindOfClass:[NSString class]] && [v length] > 0) return v;
        } @catch (NSException *e) {}
    }
    @try {
        id contact = [vc valueForKey:@"m_contact"];
        if (!contact) contact = [vc valueForKey:@"m_chatRoomContact"];
        if (contact) {
            NSString *v = [contact valueForKey:@"m_nsUsrName"];
            if (v.length) return v;
        }
    } @catch (NSException *e) {}
    return WAFindCurrentChatSession();
}

// 从 m_tableViewInfo 的 ivar 中直接取得已存在的 section 对象，避免硬编码私有类名
static id WAExtractExistingSection(id tableViewInfo) {
    unsigned int cnt = 0;
    Ivar *ivars = class_copyIvarList([tableViewInfo class], &cnt);
    id found = nil;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        if (enc && strchr(enc, '@')) {
            id val = object_getIvar(tableViewInfo, ivars[i]);
            if ([val isKindOfClass:[NSArray class]] && [(NSArray *)val count] > 0) {
                id first = [(NSArray *)val firstObject];
                if (first && [first respondsToSelector:@selector(addCell:)]) { found = first; break; }
            }
        }
    }
    free(ivars);
    if (!found) {
        for (NSString *k in @[@"m_sections", @"sections", @"m_sectionArr", @"m_arrSections"]) {
            @try {
                id arr = [tableViewInfo valueForKey:k];
                if ([arr isKindOfClass:[NSArray class]] && [(NSArray *)arr count] > 0) {
                    id first = [(NSArray *)arr firstObject];
                    if (first && [first respondsToSelector:@selector(addCell:)]) { found = first; break; }
                }
            } @catch (NSException *e) {}
        }
    }
    return found;
}

// 参数按 uintptr_t 接收，兼容宿主传 UISwitch / NSNumber / BOOL 标量三种形式
static void WAToggleAIAssistant(id self, SEL _cmd, uintptr_t arg) {
    BOOL on = NO;
    if (arg == 0 || arg == 1) {
        on = (BOOL)arg;
    } else {
        id obj = (__bridge id)(void *)arg;
        if ([obj isKindOfClass:[NSNumber class]]) on = [obj boolValue];
        else if ([obj isKindOfClass:[UISwitch class]]) on = [(UISwitch *)obj isOn];
    }
    NSString *session = WAExtractSession(self);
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

static void WARoomInfoReload(id self, SEL _cmd) {
    if (gOrigRoomReload) ((void (*)(id, SEL))gOrigRoomReload)(self, _cmd);
    @try { [WAChatInfoToggle injectIntoController:self]; }
    @catch (NSException *e) { WA_LOG(@"群聊信息页注入开关异常: %@", e.reason); }
}

static void WAContactInfoReload(id self, SEL _cmd) {
    if (gOrigContactReload) ((void (*)(id, SEL))gOrigContactReload)(self, _cmd);
    @try { [WAChatInfoToggle injectIntoController:self]; }
    @catch (NSException *e) { WA_LOG(@"聊天信息页注入开关异常: %@", e.reason); }
}

static void WAInstallChatInfoHook(const char *className, IMP replacement, IMP *originOut) {
    Class cls = objc_getClass(className);
    if (!cls) {
        WA_LOG(@"未找到类 %s，跳过聊天信息页 hook", className);
        return;
    }
    SEL sel = @selector(reloadTableData);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        WA_LOG(@"类 %s 无 reloadTableData，跳过", className);
        return;
    }
    IMP orig = method_getImplementation(m);
    if (orig == replacement) return;
    if (originOut) *originOut = orig;
    class_replaceMethod(cls, sel, replacement, method_getTypeEncoding(m));
    WA_LOG(@"已安装聊天信息页 hook: %s", className);
}

@implementation WAChatInfoToggle

+ (void)install {
    WAInstallChatInfoHook("ChatRoomInfoViewController", (IMP)WARoomInfoReload, &gOrigRoomReload);
    WAInstallChatInfoHook("ContactInfoViewController", (IMP)WAContactInfoReload, &gOrigContactReload);
}

+ (void)injectIntoController:(id)vc {
    if (!vc || ![vc isKindOfClass:[UIViewController class]]) return;
    if (objc_getAssociatedObject(vc, &kWAChatInfoInjectedKey)) return;
    NSString *session = WAExtractSession(vc);
    if (!session.length) return;
    objc_setAssociatedObject(vc, &kWAChatInfoInjectedKey, session, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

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
        id tableViewInfo = [vc valueForKey:@"m_tableViewInfo"];
        id section = tableViewInfo ? WAExtractExistingSection(tableViewInfo) : nil;
        if (!section) {
            WA_LOG(@"聊天信息页未取到可用 section: %@", session);
            return;
        }
        SEL switchCellSel = @selector(switchCellForSel:target:title:on:);
        SEL normalCellSel = @selector(normalCellForSel:target:title:accessoryType:);
        Class switchCls = WAFindClassWithClassMethod(switchCellSel);
        Class normalCls = WAFindClassWithClassMethod(normalCellSel);

        if (switchCls) {
            BOOL on = [[WAConfig shared] isSessionAllowed:session];
            id cell = ((id (*)(id, SEL, SEL, id, NSString *, BOOL))objc_msgSend)
                (switchCls, switchCellSel, toggleSel, vc, @"启用 AI 助手", on);
            if (cell) [section performSelector:@selector(addCell:) withObject:cell];
        }
        if (normalCls) {
            id testCell = ((id (*)(id, SEL, SEL, id, NSString *, NSInteger))objc_msgSend)
                (normalCls, normalCellSel, testSel, vc, @"测试 AI 接口连通性", 1);
            if (testCell) [section performSelector:@selector(addCell:) withObject:testCell];
        }
        id tableView = [tableViewInfo respondsToSelector:@selector(getTableView)] ?
            [tableViewInfo performSelector:@selector(getTableView)] : nil;
        if ([tableView respondsToSelector:@selector(reloadData)]) [tableView performSelector:@selector(reloadData)];
        WA_LOG(@"聊天信息页已插入开关与连通测试: %@ (switchCls=%@, normalCls=%@)",
               session, switchCls ? NSStringFromClass(switchCls) : @"nil", normalCls ? NSStringFromClass(normalCls) : @"nil");
    } @catch (NSException *e) {
        WA_LOG(@"聊天信息页注入异常: %@", e.reason);
    }
}

@end
