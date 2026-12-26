// 微信 8.0.81 聊天详情开关注入（依据 8.0.81 主二进制反汇编取证重写，替换 8.0.75 旧假设）
//
// 一、取证结论（ipa81/WeChat，chained fixup 解析 + 方法级反汇编）：
//  1) 群聊详情 ChatRoomInfoViewController：
//       -reloadTableData @ 0xcaa478
//         └─ -reloadProfileTableData @ 0xca6f08
//              ├─ [m_tableViewInfo clearAllSection]                     (0xca7034)
//              ├─ [self genTableViewSectionInfo]                        (0xca7210)
//              ├─ section = +[WCTableViewSectionManager sectionInfoDefaut]   (0xca70a0, 类方法 @+WCTableViewSectionManager)
//              ├─ cell    = +[WCTableViewCellManager switchCellForSel:target:title:on:]  (0xca8604, encoding @44@0:8:16@24@32B40)
//              ├─ [section addCell:cell]                                (0xca86d4)
//              ├─ [m_tableViewInfo addSection:section]                  (0xca70e0)
//              └─ 回到 -reloadTableData: [[m_tableViewInfo getTableView] reloadData]
//  2) 单聊详情 WeixinContactInfoAssist（ContactInfoViewController 的表格装配器，握有 m_tableViewInfo）：
//       -reloadTableView @ 0xb23c238 → -initData @ 0xb23a79c（clearAllSection + addProfileCardSectionWithView: +
//       addInfoAndPermissionSection + addAlbumSection + addMsgActionView）→ [[m_tableViewInfo getTableView] reloadData] (0xb23c7ec)
//  3) 开关回调链：WCTableViewNormalCellManager -switchDidChanged: @ 0xa82b5e0
//       → [rightConfig setAccssoryOn:]
//       → 若 accssoryTarget / accssoryAction 存在：performSelector:withObject:withObject:
//         传入 (leftConfig.title 文本 NSString, @(on) NSNumber)，不是 UISwitch
//       → WAChatSwitchTarget 按 UISwitch / NSNumber 两种形态解析开关状态
//  4) 8.0.81 已无 WCTableViewSectionInfo 类；section 工厂为 +WCTableViewSectionManager，cell 工厂为
//     +WCTableViewCellManager / +WCTableViewNormalCellManager，管理器为 WCTableViewManager（MMTableViewInfo 继承它）。
//
// 二、注入策略：在宿主每次重建表格（reloadProfileTableData / initData）之后追加一个独立 section：
//       section = +[WCTableViewSectionManager sectionInfoDefaut]
//       [section addCell:+[WCTableViewCellManager switchCellForSel:target:title:on:]]
//       [m_tableViewInfo addSection:section]
//   不修改宿主任何既有 section/cell，不替换 ivar 类型，不依赖已消失的旧类。
#import "WAChatInfoToggle.h"
#import "WAConfig.h"
#import "WAPrefix.h"
#include <string.h>

static BOOL gWAInstalled = NO;
static IMP gWAGroupOrigReloadProfile = NULL;
static IMP gWAGroupOrigReloadTableData = NULL;
static IMP gWASingleOrigInitData = NULL;
static IMP gWASingleOrigReloadTableView = NULL;
static char kWASectionAssocKey;

// 开关回调目标：每个会话持有一个，常驻内存（accssoryTarget 可能以 weak 持有）
@interface WAChatSwitchTarget : NSObject
@property (nonatomic, copy) NSString *session;
// 宿主用 performSelector:withObject:withObject: 回调：(标题 NSString, @(on) NSNumber)
- (void)waToggleAIAssistant:(id)first withObject:(id)second;
@end

static NSMutableDictionary<NSString *, WAChatSwitchTarget *> *gWASwitchTargets = nil;

@implementation WAChatSwitchTarget

- (void)waToggleAIAssistant:(id)first withObject:(id)second {
    if (!self.session.length) return;
    BOOL on;
    if ([second isKindOfClass:[NSNumber class]]) {
        on = [(NSNumber *)second boolValue];
    } else if ([first isKindOfClass:[UISwitch class]]) {
        on = [(UISwitch *)first isOn];
    } else if ([first isKindOfClass:[NSNumber class]]) {
        on = [(NSNumber *)first boolValue];
    } else {
        on = ![[WAConfig shared] isSessionAllowed:self.session];
    }
    [[WAConfig shared] setSessionEnabled:self.session enabled:on];
    WADiagLog(@"聊天详情开关触发: on=%d session=%@ arg0=%@ arg1=%@",
              on, self.session,
              first ? NSStringFromClass([first class]) : @"nil",
              second ? NSStringFromClass([second class]) : @"nil");
}

+ (WAChatSwitchTarget *)targetForSession:(NSString *)session {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gWASwitchTargets = [NSMutableDictionary dictionary];
    });
    @synchronized (gWASwitchTargets) {
        WAChatSwitchTarget *t = gWASwitchTargets[session];
        if (!t) {
            t = [[WAChatSwitchTarget alloc] init];
            t.session = session;
            gWASwitchTargets[session] = t;
        }
        return t;
    }
}

@end

#pragma mark - 宿主对象取值

static NSString *WAContactUserName(id contact) {
    if (!contact) return nil;
    for (NSString *k in @[@"m_nsUsrName", @"m_nsUserName", @"m_nsChatName"]) {
        @try {
            id v = [contact valueForKey:k];
            if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] >= 3) return v;
        } @catch (NSException *e) {}
    }
    return nil;
}

// 群聊：ChatRoomInfoViewController.m_chatRoomContact(CContact).m_nsUsrName = xxx@chatroom
// 单聊：WeixinContactInfoAssist.m_contact / m_chatContact(CContact).m_nsUsrName = 对方用户名
static NSString *WASessionOfDetailOwner(id owner) {
    if (!owner) return nil;
    for (NSString *k in @[@"m_chatRoomContact", @"m_contact", @"m_chatContact"]) {
        @try {
            id c = [owner valueForKey:k];
            NSString *u = WAContactUserName(c);
            if (u.length) return u;
        } @catch (NSException *e) {}
    }
    return nil;
}

static id WATableManagerOfOwner(id owner) {
    if (!owner) return nil;
    @try {
        id mgr = [owner valueForKey:@"m_tableViewInfo"];
        if (mgr && [mgr respondsToSelector:NSSelectorFromString(@"getTableView")]) return mgr;
    } @catch (NSException *e) {}
    // 兜底：扫描强引用 ivar，找带 getTableView 的表格管理器（只读，不改宿主 ivar）
    unsigned int cnt = 0;
    Ivar *ivars = class_copyIvarList([owner class], &cnt);
    id found = nil;
    for (unsigned int i = 0; i < cnt; i++) {
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        if (!enc || enc[0] != '@') continue;
        id val = nil;
        @try { val = object_getIvar(owner, ivars[i]); } @catch (NSException *e) { continue; }
        if (val && [val respondsToSelector:NSSelectorFromString(@"getTableView")] &&
            [val respondsToSelector:NSSelectorFromString(@"addSection:")]) {
            found = val;
            break;
        }
    }
    free(ivars);
    return found;
}

#pragma mark - 注入

static void WAInjectSwitchSection(id owner, NSString *stage) {
    if (!NSClassFromString(@"WCTableViewSectionManager") || !NSClassFromString(@"WCTableViewCellManager")) {
        WADiagLog(@"聊天详情跳过: 未找到 8.0.81 表格工厂类 (%@)", stage);
        return;
    }
    NSString *session = WASessionOfDetailOwner(owner);
    id tableManager = WATableManagerOfOwner(owner);
    if (!session.length || !tableManager) {
        WADiagLog(@"聊天详情跳过(%@): owner=%@ session=%@ tableManager=%@",
                  stage, NSStringFromClass([owner class]), session ?: @"nil", tableManager ? @"ok" : @"nil");
        return;
    }

    Class secCls = NSClassFromString(@"WCTableViewSectionManager");
    Class cellCls = NSClassFromString(@"WCTableViewCellManager");
    SEL defaultSecSel = NSSelectorFromString(@"sectionInfoDefaut");       // + (id)sectionInfoDefaut
    SEL switchSel = NSSelectorFromString(@"switchCellForSel:target:title:on:");
    SEL addCellSel = NSSelectorFromString(@"addCell:");
    SEL addSectionSel = NSSelectorFromString(@"addSection:");
    SEL getAllSectionsSel = NSSelectorFromString(@"getAllSections");
    SEL getTableViewSel = NSSelectorFromString(@"getTableView");
    SEL reloadDataSel = sel_registerName("reloadData");

    @try {
        // 同一轮宿主重建中避免重复追加（宿主 clearAllSection 后旧 section 不再在列表里）
        id old = objc_getAssociatedObject(tableManager, &kWASectionAssocKey);
        if (old && [tableManager respondsToSelector:getAllSectionsSel]) {
            id all = ((id (*)(id, SEL))objc_msgSend)(tableManager, getAllSectionsSel);
            if ([all isKindOfClass:[NSArray class]] && [(NSArray *)all containsObject:old]) {
                return;  // 已注入且宿主未重建
            }
        }

        id section = ((id (*)(id, SEL))objc_msgSend)((id)secCls, defaultSecSel);
        if (!section) {
            WADiagLog(@"聊天详情注入失败(%@): sectionInfoDefaut 返回 nil", stage);
            return;
        }

        WAChatSwitchTarget *target = [WAChatSwitchTarget targetForSession:session];
        BOOL on = [[WAConfig shared] isSessionAllowed:session];
        id cell = ((id (*)(id, SEL, SEL, id, NSString *, BOOL))objc_msgSend)(
            (id)cellCls, switchSel, @selector(waToggleAIAssistant:withObject:), target, @"启用 AI 助手", on);
        if (!cell) {
            WADiagLog(@"聊天详情注入失败(%@): switchCellForSel 返回 nil", stage);
            return;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(section, addCellSel, cell);
        ((void (*)(id, SEL, id))objc_msgSend)(tableManager, addSectionSel, section);
        objc_setAssociatedObject(tableManager, &kWASectionAssocKey, section, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

        id tableView = ((id (*)(id, SEL))objc_msgSend)(tableManager, getTableViewSel);
        if (tableView && [tableView respondsToSelector:reloadDataSel]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                @try {
                    if ([tableView respondsToSelector:reloadDataSel]) {
                        ((void (*)(id, SEL))objc_msgSend)(tableView, reloadDataSel);
                    }
                } @catch (NSException *e) {
                    WADiagLog(@"聊天详情表格刷新异常: %@", e.reason);
                }
            });
        }
        WADiagLog(@"聊天详情注入结果: session=%@ on=%d stage=%@ owner=%@ section=%@",
                  session, on, stage, NSStringFromClass([owner class]), NSStringFromClass([section class]));
    } @catch (NSException *e) {
        WADiagLog(@"聊天详情注入异常(%@): %@", stage, e.reason);
    }
}

#pragma mark - Hook

// 群聊详情：ChatRoomInfoViewController -reloadProfileTableData (v16@0:8 @ 0xca6f08)
static void WAGroupReloadProfileIMP(id self, SEL _cmd) {
    if (gWAGroupOrigReloadProfile) {
        ((void (*)(id, SEL))gWAGroupOrigReloadProfile)(self, _cmd);
    }
    WAInjectSwitchSection(self, @"group.reloadProfileTableData");
}

// 群聊详情兜底：旧版微信（无 reloadProfileTableData）挂在 -reloadTableData
static void WAGroupReloadTableDataIMP(id self, SEL _cmd) {
    if (gWAGroupOrigReloadTableData) {
        ((void (*)(id, SEL))gWAGroupOrigReloadTableData)(self, _cmd);
    }
    WAInjectSwitchSection(self, @"group.reloadTableData");
}

// 单聊详情：WeixinContactInfoAssist -initData (v16@0:8 @ 0xb23a79c)
static void WASingleInitDataIMP(id self, SEL _cmd) {
    if (gWASingleOrigInitData) {
        ((void (*)(id, SEL))gWASingleOrigInitData)(self, _cmd);
    }
    WAInjectSwitchSection(self, @"single.initData");
}

// 单聊详情兜底：旧版微信（无 initData）挂在 -reloadTableView
static void WASingleReloadTableViewIMP(id self, SEL _cmd) {
    if (gWASingleOrigReloadTableView) {
        ((void (*)(id, SEL))gWASingleOrigReloadTableView)(self, _cmd);
    }
    WAInjectSwitchSection(self, @"single.reloadTableView");
}

// 注意：method_getTypeEncoding 返回的是带偏移的完整编码（如 "v16@0:8"），
// 不能用 "v@:" 前缀比较（v1.6.0 因此两个 hook 全部被判 FAIL）。只校验首字符为 v（void 返回）。
static IMP WAReplaceVoidMethod(Class cls, const char *selName, IMP newImp, NSString *tag) {
    if (!cls) {
        WADiagLog(@"hook 失败(%@): 类不存在", tag);
        return NULL;
    }
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        WADiagLog(@"hook 失败(%@): %@ 上无方法 -%s", tag, NSStringFromClass(cls), selName);
        return NULL;
    }
    const char *enc = method_getTypeEncoding(m);
    if (!enc || enc[0] != 'v') {
        WADiagLog(@"hook 失败(%@): -%s 返回类型非 void enc=%s", tag, selName, enc ? enc : "(null)");
        return NULL;
    }
    IMP orig = method_getImplementation(m);
    if (!orig) {
        WADiagLog(@"hook 失败(%@): -%s 原 IMP 为空", tag, selName);
        return NULL;
    }
    if (orig == newImp) {
        WADiagLog(@"hook 跳过(%@): -%s 已指向本插件实现", tag, selName);
        return NULL;
    }
    method_setImplementation(m, newImp);
    WADiagLog(@"hook 成功(%@): %@ -%s enc=%s", tag, NSStringFromClass(cls), selName, enc);
    return orig;
}

@implementation WAChatInfoToggle

+ (void)install {
    if (gWAInstalled) return;
    gWAInstalled = YES;

    Class groupCls = objc_getClass("ChatRoomInfoViewController");
    if (groupCls) {
        gWAGroupOrigReloadProfile = WAReplaceVoidMethod(groupCls, "reloadProfileTableData",
                                                        (IMP)WAGroupReloadProfileIMP, @"group.reloadProfileTableData");
        if (!gWAGroupOrigReloadProfile) {
            gWAGroupOrigReloadTableData = WAReplaceVoidMethod(groupCls, "reloadTableData",
                                                              (IMP)WAGroupReloadTableDataIMP, @"group.reloadTableData(兜底)");
        }
        WADiagLog(@"群聊详情 hook: profile=%d reloadTableData=%d",
                  gWAGroupOrigReloadProfile != NULL, gWAGroupOrigReloadTableData != NULL);
    } else {
        WADiagLog(@"未找到 ChatRoomInfoViewController");
    }

    Class singleCls = objc_getClass("WeixinContactInfoAssist");
    if (singleCls) {
        gWASingleOrigInitData = WAReplaceVoidMethod(singleCls, "initData",
                                                    (IMP)WASingleInitDataIMP, @"single.initData");
        if (!gWASingleOrigInitData) {
            gWASingleOrigReloadTableView = WAReplaceVoidMethod(singleCls, "reloadTableView",
                                                               (IMP)WASingleReloadTableViewIMP, @"single.reloadTableView(兜底)");
        }
        WADiagLog(@"单聊详情 hook: initData=%d reloadTableView=%d",
                  gWASingleOrigInitData != NULL, gWASingleOrigReloadTableView != NULL);
    } else {
        WADiagLog(@"未找到 WeixinContactInfoAssist");
    }

    WADiagLog(@"聊天详情 hook 安装完成: group=%d single=%d",
              (gWAGroupOrigReloadProfile != NULL || gWAGroupOrigReloadTableData != NULL),
              (gWASingleOrigInitData != NULL || gWASingleOrigReloadTableView != NULL));
}

@end
