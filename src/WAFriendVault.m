// 密友 / 隐藏会话：对齐 MiYou 的密友功能（密友列表、密群列表、隐藏会话、解锁密码）。
// 8.0.75 真实宿主结构：会话总表在 MainSessionMgr（MMUserService），字段
// _topSessions / _normalSessions / _allTopSessions（元素为 MainSessionInfoItem，内含 mainSession ->
// MMSessionInfo，m_nsUserName 为会话 id）；置顶接口 TopSessionByName: / 取消置顶 UntopSessionByName:
// 在 MMNewSessionMgr；好友列表来自 CContactMgr -getContactList:contactType:（listType=1, contactType=0）。
// 隐藏实现：v1.10.1 起改为 hook 宿主自己的会话可见性判定 +[MainSessionMgr canShowInMainFrame:]，
// 宿主 rebuildMainSessions 在构建 _topSessions/_normalSessions/_allTopSessions 时逐个调用它，
// 返回 NO 即由宿主自己跳过该会话。绝不再直接删改宿主数组（v1.10.0 那样做会导致宿主随后的
// 会话读取拿到已释放/错位的指针而 SIGSEGV，且会破坏置顶计数）。
// 密友 = 隐藏聊天（不置顶）；历史版本置顶过的密友会话在启动时自动取消置顶。
#import "WAFriendVault.h"
#import "WAConfig.h"
#import "WAConceal.h"
#import "WAUnreadGuard.h"
#include <string.h>
#include <stdint.h>

static IMP gOrigCanShowInMainFrame = NULL;
static NSSet<NSString *> *gWAHiddenCache = nil;
static NSMutableSet<NSString *> *gWAUntoppedSessions = nil;
static NSHashTable *gWAContactLogics = nil;    // weak refs to ContactsDataLogic
static NSHashTable *gWAContactDelegates = nil; // weak refs to ContactsViewController 等 delegate
static IMP gOrigContactsLogicInit = NULL;
static IMP gOrigContactsReload = NULL;

static NSString *WASessionIdFromObjectDepth(id obj, NSInteger depth) {
    if (!obj || obj == [NSNull null] || depth > 4) return nil;
    if ([obj isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)obj;
        if (s.length >= 6 && s.length <= 128 &&
            ([s containsString:@"@chatroom"] || [s hasPrefix:@"wxid_"] || [s hasPrefix:@"gh_"])) return s;
        return nil;
    }
    if ([obj isKindOfClass:[NSArray class]] || [obj isKindOfClass:[NSDictionary class]] ||
        [obj isKindOfClass:[UIView class]] || [obj isKindOfClass:[NSNumber class]]) return nil;
    // MainSessionInfoItem 包着 MMSessionInfo
    if ([obj respondsToSelector:@selector(mainSession)]) {
        id inner = nil;
        @try { inner = ((id (*)(id, SEL))objc_msgSend)(obj, @selector(mainSession)); } @catch (NSException *e) {}
        NSString *sid = WASessionIdFromObjectDepth(inner, depth + 1);
        if (sid.length) return sid;
    }
    NSArray<NSString *> *keys = @[@"m_nsUserName", @"m_nsUsrName", @"m_nsChatName", @"m_nsChatRoomUserName",
                                  @"m_sessionName", @"m_nsUserWeChatName", @"userName", @"username"];
    for (NSString *k in keys) {
        @try {
            id v = [obj valueForKey:k];
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length >= 6) return v;
        } @catch (NSException *e) {}
    }
    if ([obj respondsToSelector:@selector(getUserName)]) {
        @try {
            id v = ((id (*)(id, SEL))objc_msgSend)(obj, @selector(getUserName));
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length >= 6) return v;
        } @catch (NSException *e) {}
    }
    return nil;
}

static id WAFindService(NSString *className) {
    Class cls = objc_getClass(className.UTF8String);
    if (!cls) return nil;
    Class centerCls = objc_getClass("MMServiceCenter");
    if (centerCls) {
        @try {
            id center = ((id (*)(id, SEL))objc_msgSend)(centerCls, @selector(defaultCenter));
            id svc = [center getService:cls];
            if (svc) return svc;
        } @catch (NSException *e) {}
    }
    @try {
        if ([cls respondsToSelector:@selector(sharedInstance)]) {
            return ((id (*)(id, SEL))objc_msgSend)(cls, @selector(sharedInstance));
        }
    } @catch (NSException *e) {}
    return nil;
}

static id WAContactMgrService(void) {
    return WAFindService(@"CContactMgr");
}

static NSString *WAContactDisplayName(id c) {
    if (!c) return nil;
    NSString *name = nil;
    if ([c respondsToSelector:@selector(getContactDisplayName)]) {
        @try {
            id v = ((id (*)(id, SEL))objc_msgSend)(c, @selector(getContactDisplayName));
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) name = v;
        } @catch (NSException *e) {}
    }
    if (!name.length) {
        for (NSString *k in @[@"m_nsRemark", @"m_nsNickName", @"m_nsUsrName"]) {
            @try {
                id v = [c valueForKey:k];
                if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) { name = v; break; }
            } @catch (NSException *e) {}
        }
    }
    return name;
}

static NSString *WAContactPinyin(id c, NSString *name) {
    if (c) {
        for (NSString *k in @[@"m_nsDisplayNamePY", @"m_nsRemarkPYFull", @"m_nsFullPY", @"m_nsShortPY"]) {
            @try {
                id v = [c valueForKey:k];
                if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) return v;
            } @catch (NSException *e) {}
        }
    }
    return name ?: @"";
}

static NSDictionary *WAContactDict(id c, BOOL group) {
    if (!c) return nil;
    NSString *sid = [WAFriendVault sessionIdFromObject:c];
    if (!sid.length) {
        @try {
            id v = [c valueForKey:@"m_nsUsrName"];
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) sid = v;
        } @catch (NSException *e) {}
    }
    if (!sid.length) return nil;
    NSString *name = WAContactDisplayName(c) ?: sid;
    NSString *py = WAContactPinyin(c, name);
    NSString *trimmed = [py stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    unichar ch = trimmed.length ? [trimmed characterAtIndex:0] : 0;
    if (ch >= 'a' && ch <= 'z') ch = (unichar)(ch - 32);
    if (!((ch >= 'A' && ch <= 'Z'))) ch = '#';
    NSString *letter = [NSString stringWithCharacters:&ch length:1];
    NSString *avatar = @"";
    @try {
        id v = [c valueForKey:@"m_nsHeadImgUrl"];
        if ([v isKindOfClass:[NSString class]]) avatar = v;
    } @catch (NSException *e) {}
    if (!avatar.length) {
        @try {
            id v = [c valueForKey:@"m_nsHeadHDImgUrl"];
            if ([v isKindOfClass:[NSString class]]) avatar = v;
        } @catch (NSException *e) {}
    }
    return @{@"id": sid, @"name": name, @"pinyin": py ?: @"", @"letter": letter,
             @"avatar": avatar, @"group": @(group)};
}

static id WAContactByName(NSString *sid) {
    if (!sid.length) return nil;
    id mgr = WAContactMgrService();
    if (!mgr || ![mgr respondsToSelector:@selector(getContactByName:)]) return nil;
    @try {
        return ((id (*)(id, SEL, id))objc_msgSend)(mgr, @selector(getContactByName:), sid);
    } @catch (NSException *e) { return nil; }
}

static NSDictionary *WASyntheticContactDict(NSString *sid, BOOL group) {
    if (!sid.length) return nil;
    id c = WAContactByName(sid);
    NSDictionary *d = WAContactDict(c, group);
    if (d) return d;
    return @{@"id": sid, @"name": sid, @"pinyin": sid, @"letter": @"#", @"avatar": @"", @"group": @(group)};
}

static NSComparisonResult WACompareContacts(NSDictionary *a, NSDictionary *b) {
    NSString *la = a[@"letter"] ?: @"#", *lb = b[@"letter"] ?: @"#";
    NSComparisonResult r = [la compare:lb];
    if (r != NSOrderedSame) return r;
    NSString *pa = a[@"pinyin"] ?: a[@"name"] ?: @"", *pb = b[@"pinyin"] ?: b[@"name"] ?: @"";
    r = [pa localizedCaseInsensitiveCompare:pb];
    if (r != NSOrderedSame) return r;
    return [a[@"name"] localizedCompare:b[@"name"]];
}

// 取会话的 wxid / 群 id：MMSessionInfo 直接有 m_nsUserName；兼容字符串与包一层的对象
static NSString *WASessionUsernameFast(id session) {
    if (!session) return nil;
    if ([session isKindOfClass:[NSString class]]) return (NSString *)session;
    @try {
        if ([session respondsToSelector:@selector(m_nsUserName)]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(session, @selector(m_nsUserName));
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) return (NSString *)v;
        }
    } @catch (NSException *e) {}
    @try {
        if ([session respondsToSelector:@selector(mainSession)]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(session, @selector(mainSession));
            if (inner && inner != session) return WASessionUsernameFast(inner);
        }
    } @catch (NSException *e) {}
    @try {
        id v = [session valueForKey:@"m_nsUserName"];
        if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) return (NSString *)v;
    } @catch (NSException *e) {}
    return nil;
}

// 宿主 +[MainSessionMgr canShowInMainFrame:]（类方法，参数为 MMSessionInfo / MainSessionInfoItem）
// rebuildMainSessions 的循环：if (![MainSessionMgr canShowInMainFrame:session]) continue;
// 我们只在会话属于隐藏集合时返回 NO，其余全部交还原实现，保证品牌服务号/折叠/聊天框等逻辑不变。
static BOOL WACanShowInMainFrameIMP(id self, SEL _cmd, id session) {
    @try {
        NSString *sid = WASessionUsernameFast(session);
        if (sid.length) {
            NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
            if (hidden.count && [hidden containsObject:sid]) return NO;
        }
    } @catch (NSException *e) {}
    if (gOrigCanShowInMainFrame) {
        return ((BOOL (*)(id, SEL, id))gOrigCanShowInMainFrame)(self, _cmd, session);
    }
    return YES;
}

// 通讯录过滤：CContactMgr 多个联系人列表 getter 都返回副本，剔除隐藏/密友联系人。
// 8.0.75 的通讯录页不一定走 getContactList:contactType:（可能是 needLoadExt / getAllContactList
// 等变体），所以把所有可能返回 CContact 数组的方法一起挂钩，哪个被通讯录调用都能过滤。
static __thread BOOL tWABypassContactFilter = NO;
typedef struct { SEL sel; IMP orig; } WAContactListOrigRec;
static WAContactListOrigRec gWAContactListOrigs[16];
static int gWAContactListOrigCount = 0;

static NSArray *WAFilterContactList(NSArray *list, SEL cmd) {
    if (tWABypassContactFilter || ![list isKindOfClass:[NSArray class]] || !list.count) return list;
    @try {
        NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
        if (!hidden.count) return list;
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:list.count];
        NSUInteger removed = 0;
        for (id c in list) {
            NSString *sid = [WAFriendVault sessionIdFromObject:c];
            if (sid.length && [hidden containsObject:sid]) { removed++; continue; }
            [out addObject:c];
        }
        if (removed) {
            WADiagLog(@"密友·通讯录过滤 %lu 项 (%s)", (unsigned long)removed, sel_getName(cmd));
            return out;
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·通讯录过滤异常: %@", e.reason);
    }
    return list;
}

// 所有被挂钩的列表方法参数均为 0~3 个整型/布尔参数，用通用寄存器签名转发即可。
static NSArray *WAGenericContactListFilterIMP(id self, SEL _cmd, uintptr_t a1, uintptr_t a2, uintptr_t a3) {
    IMP orig = NULL;
    for (int i = 0; i < gWAContactListOrigCount; i++) {
        if (sel_isEqual(_cmd, gWAContactListOrigs[i].sel)) { orig = gWAContactListOrigs[i].orig; break; }
    }
    NSArray *list = nil;
    if (orig) {
        list = ((NSArray *(*)(id, SEL, uintptr_t, uintptr_t, uintptr_t))orig)(self, _cmd, a1, a2, a3);
    }
    return WAFilterContactList(list, _cmd);
}

// 记录通讯录数据逻辑实例（ContactsDataLogic）及其 delegate（ContactsViewController），
// 供锁屏/解锁后主动重载通讯录 UI，避免已渲染的通讯录缓存仍停留在隐藏态。
// 8.0.75: -[ContactsDataLogic initWithScene:delegate:sort:extendChatRoom:]
// 寄存器: x2=scene, x3=delegate, x4=sort, x5=extendChatRoom
static id WAContactsLogicInitIMP(id self, SEL _cmd, long scene, id delegate, long sort, long extendChatRoom) {
    id result = self;
    if (gOrigContactsLogicInit) {
        result = ((id (*)(id, SEL, long, id, long, long))gOrigContactsLogicInit)(self, _cmd, scene, delegate, sort, extendChatRoom);
    }
    @try {
        if (!gWAContactLogics) gWAContactLogics = [NSHashTable weakObjectsHashTable];
        if (!gWAContactDelegates) gWAContactDelegates = [NSHashTable weakObjectsHashTable];
        if (result) [gWAContactLogics addObject:result];
        if (delegate) [gWAContactDelegates addObject:delegate];
        WADiagLog(@"密友·已记录通讯录数据逻辑(delegate=%@)", delegate ? NSStringFromClass([delegate class]) : @"nil");
    } @catch (NSException *e) {}
    return result;
}

// 每次 ContactsDataLogic reloadContacts 时记录实例与其 m_delegate（捕获启动早期已创建、
// 没走到 init hook 的实例）。
static void WAReloadContactsIMP(id self, SEL _cmd) {
    if (gOrigContactsReload) {
        ((void (*)(id, SEL))gOrigContactsReload)(self, _cmd);
    }
    @try {
        if (!gWAContactLogics) gWAContactLogics = [NSHashTable weakObjectsHashTable];
        if (!gWAContactDelegates) gWAContactDelegates = [NSHashTable weakObjectsHashTable];
        BOOL isNew = ![gWAContactLogics containsObject:self];
        [gWAContactLogics addObject:self];
        id del = nil;
        if ([self respondsToSelector:NSSelectorFromString(@"m_delegate")]) {
            del = ((id (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"m_delegate"));
        }
        if (del) [gWAContactDelegates addObject:del];
        if (isNew) {
            WADiagLog(@"密友·已记录通讯录数据逻辑(reloadContacts delegate=%@)", del ? NSStringFromClass([del class]) : @"nil");
        }
    } @catch (NSException *e) {}
}

@interface WAFriendVault ()
+ (id)favoriteTopTarget;
+ (void)invalidateHiddenCache;
+ (void)refreshContactViews;
@end

@implementation WAFriendVault

+ (NSString *)sessionIdFromObject:(id)obj {
    return WASessionIdFromObjectDepth(obj, 0);
}

+ (void)invalidateHiddenCache {
    @synchronized (self) { gWAHiddenCache = nil; }
}

// 全部隐藏集合（隐藏会话 + 开启密友后的密友好友/密友群聊），带进程内缓存；
// canShowInMainFrame: 在宿主重建会话列表时会被逐条调用，缓存避免重复建集合。
+ (NSSet<NSString *> *)effectiveHiddenSessions {
    @synchronized (self) {
        if (gWAHiddenCache) return gWAHiddenCache;
    }
    NSSet<NSString *> *snap = nil;
    if ([WAConceal isUnlockedTemporarily]) {
        snap = [NSSet set];
    } else {
        WAConfig *cfg = WAConfig.shared;
        NSMutableSet<NSString *> *set = [NSMutableSet set];
        if (cfg.vaultHideEnabled) [set addObjectsFromArray:cfg.vaultHiddenSessions];
        if (cfg.vaultEnabled) {
            [set addObjectsFromArray:cfg.vaultFavoriteSessions];
            [set addObjectsFromArray:cfg.vaultFavoriteGroups];
        }
        snap = [set copy];
    }
    @synchronized (self) { gWAHiddenCache = snap; }
    return snap;
}

+ (NSArray<NSDictionary *> *)friendsForPicker {
    id mgr = WAContactMgrService();
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    if (mgr && [mgr respondsToSelector:@selector(getContactList:contactType:)]) {
        NSArray *list = nil;
        tWABypassContactFilter = YES;
        @try {
            list = ((id (*)(id, SEL, unsigned int, unsigned int))objc_msgSend)(mgr, @selector(getContactList:contactType:), 1u, 0u);
        } @catch (NSException *e) {
            WADiagLog(@"密友·读取好友列表异常: %@", e.reason);
        } @finally {
            tWABypassContactFilter = NO;
        }
        if ([list isKindOfClass:[NSArray class]]) {
            for (id c in list) {
                NSDictionary *d = WAContactDict(c, NO);
                if (!d) continue;
                NSString *sid = d[@"id"];
                if (![sid isKindOfClass:[NSString class]] || !sid.length) continue;
                if ([sid containsString:@"@chatroom"] || [sid hasPrefix:@"gh_"] || [sid isEqualToString:@"filehelper"]) continue;
                int uiType = 0;
                @try { uiType = [[c valueForKey:@"m_uiType"] intValue]; } @catch (NSException *e) {}
                if (uiType == 1 || uiType == 2 || uiType == 3) continue;
                if ([seen containsObject:sid]) continue;
                [seen addObject:sid];
                [out addObject:d];
            }
        }
    }
    WADiagLog(@"密友·读取好友列表 %lu 人 (CContactMgr=%@)", (unsigned long)out.count, mgr ? @"是" : @"否");
    return [out sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return WACompareContacts(a, b);
    }];
}

+ (NSArray<NSDictionary *> *)groupsForPicker {
    id mgr = WAContactMgrService();
    NSMutableDictionary<NSString *, NSDictionary *> *map = [NSMutableDictionary dictionary];
    // 1) CContactMgr 群聊列表（listType=2 在部分版本返回群聊；结果统一按 @chatroom / 类型过滤）
    if (mgr && [mgr respondsToSelector:@selector(getContactList:contactType:)]) {
        NSArray *list = nil;
        tWABypassContactFilter = YES;
        @try {
            list = ((id (*)(id, SEL, unsigned int, unsigned int))objc_msgSend)(mgr, @selector(getContactList:contactType:), 2u, 0u);
        } @catch (NSException *e) {} @finally {
            tWABypassContactFilter = NO;
        }
        if ([list isKindOfClass:[NSArray class]]) {
            for (id c in list) {
                NSDictionary *d = WAContactDict(c, YES);
                if (!d) continue;
                NSString *sid = d[@"id"];
                BOOL isRoom = [sid containsString:@"@chatroom"];
                BOOL typeRoom = NO;
                @try { typeRoom = [[c valueForKey:@"m_uiType"] intValue] == 2; } @catch (NSException *e) {}
                if (!isRoom && !typeRoom) continue;
                map[sid] = d;
            }
        }
    }
    // 2) MMNewSessionMgr 会话列表里的群聊（保证最近聊过的群都能出现在选择列表）
    id sessMgr = WAFindService(@"MMNewSessionMgr");
    if (sessMgr && [sessMgr respondsToSelector:@selector(GetSessionInfoList)]) {
        NSArray *sessions = nil;
        @try {
            id v = ((id (*)(id, SEL))objc_msgSend)(sessMgr, @selector(GetSessionInfoList));
            if ([v isKindOfClass:[NSArray class]]) sessions = v;
        } @catch (NSException *e) {}
        for (id item in sessions) {
            NSString *sid = [self sessionIdFromObject:item];
            if (!sid.length || ![sid containsString:@"@chatroom"]) continue;
            if (map[sid]) continue;
            NSDictionary *d = WASyntheticContactDict(sid, YES);
            if (d) map[sid] = d;
        }
    }
    // 3) 配置里已有的群聊（密友/隐藏/密群）即使暂时找不到联系人也保留
    WAConfig *cfg = WAConfig.shared;
    NSMutableSet<NSString *> *extra = [NSMutableSet setWithArray:cfg.vaultFavoriteGroups];
    for (NSString *sid in cfg.vaultFavoriteSessions) if ([sid containsString:@"@chatroom"]) [extra addObject:sid];
    for (NSString *sid in cfg.vaultHiddenSessions) if ([sid containsString:@"@chatroom"]) [extra addObject:sid];
    for (NSString *sid in extra) {
        if (!sid.length || map[sid]) continue;
        NSDictionary *d = WASyntheticContactDict(sid, YES);
        if (d) map[sid] = d;
    }
    WADiagLog(@"密友·读取群聊列表 %lu 个", (unsigned long)map.count);
    return [[map allValues] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return WACompareContacts(a, b);
    }];
}

+ (NSArray<NSDictionary *> *)sessionsForPicker {
    NSMutableArray<NSDictionary *> *all = [NSMutableArray array];
    [all addObjectsFromArray:[self friendsForPicker]];
    [all addObjectsFromArray:[self groupsForPicker]];
    return [all sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return WACompareContacts(a, b);
    }];
}

+ (NSString *)displayNameForSession:(NSString *)session {
    if (!session.length) return @"";
    id c = WAContactByName(session);
    NSString *name = WAContactDisplayName(c);
    return name.length ? name : session;
}

+ (void)install {
    Class cls = objc_getClass("MainSessionMgr");
    if (!cls) {
        WADiagLog(@"密友·未找到 MainSessionMgr（该版本会话列表结构不同），隐藏会话不生效");
        return;
    }
    SEL showSel = NSSelectorFromString(@"canShowInMainFrame:");
    Method m = class_getClassMethod(cls, showSel);
    BOOL isClassMethod = YES;
    if (!m) {
        m = class_getInstanceMethod(cls, showSel);
        isClassMethod = NO;
    }
    if (!m) {
        WADiagLog(@"密友·MainSessionMgr 无 canShowInMainFrame:，隐藏会话不生效");
        return;
    }
    const char *enc = method_getTypeEncoding(m);
    IMP orig = method_getImplementation(m);
    if (enc && (enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACanShowInMainFrameIMP) {
        gOrigCanShowInMainFrame = orig;
        method_setImplementation(m, (IMP)WACanShowInMainFrameIMP);
        WADiagLog(@"密友·已 hook MainSessionMgr %ccanShowInMainFrame: enc=%s", isClassMethod ? '+' : '-', enc);
    } else {
        WADiagLog(@"密友·跳过 canShowInMainFrame: (签名 %s)", enc ?: "nil");
    }
    // 通讯录隐藏：hook CContactMgr 所有可能返回联系人数组的列表方法
    Class cmCls = objc_getClass("CContactMgr");
    if (cmCls) {
        // 只挂钩返回联系人数组（类型编码以 '@' 开头）的方法。
        // 注意 getAllContactList:listType: / getAllContactNoExtInfoList:... 在 8.0.75/8.0.81
        // 返回 BOOL（类型编码 B...），不是数组；按数组处理会把返回值 1 当对象解引用而闪退（v1.11.8）。
        const char *cmSels[] = {
            "getContactList:contactType:",
            "getContactList:contactType:needLoadExt:",
            "getContactListByTypeExt:listType:",
            "getCustAsstContactList"
        };
        int hookedCount = 0;
        for (int i = 0; i < (int)(sizeof(cmSels) / sizeof(cmSels[0])); i++) {
            SEL cmSel = NSSelectorFromString([NSString stringWithUTF8String:cmSels[i]]);
            Method cm = class_getInstanceMethod(cmCls, cmSel);
            if (!cm) continue;
            const char *enc = method_getTypeEncoding(cm);
            if (!enc || enc[0] != '@') {
                WADiagLog(@"密友·跳过 CContactMgr %s (返回类型 %s 非联系人数组)", cmSels[i], enc ?: "nil");
                continue;
            }
            IMP orig = method_getImplementation(cm);
            if (!orig || orig == (IMP)WAGenericContactListFilterIMP) continue;
            if (gWAContactListOrigCount < 16) {
                gWAContactListOrigs[gWAContactListOrigCount].sel = cmSel;
                gWAContactListOrigs[gWAContactListOrigCount].orig = orig;
                gWAContactListOrigCount++;
                method_setImplementation(cm, (IMP)WAGenericContactListFilterIMP);
                hookedCount++;
                WADiagLog(@"密友·已 hook CContactMgr %s enc=%s", cmSels[i], enc);
            }
        }
        if (!hookedCount) {
            WADiagLog(@"密友·CContactMgr 无联系人列表方法，通讯录隐藏不可用");
        }
    }
    // 记录 ContactsDataLogic / 主动刷新通讯录 UIView 的挂钩
    Class cdl = objc_getClass("ContactsDataLogic");
    if (cdl) {
        SEL initSel = NSSelectorFromString(@"initWithScene:delegate:sort:extendChatRoom:");
        Method im = class_getInstanceMethod(cdl, initSel);
        if (im && method_getImplementation(im) != (IMP)WAContactsLogicInitIMP) {
            gOrigContactsLogicInit = method_getImplementation(im);
            method_setImplementation(im, (IMP)WAContactsLogicInitIMP);
            WADiagLog(@"密友·已 hook ContactsDataLogic initWithScene:delegate:sort:extendChatRoom:");
        }
        Method rm = class_getInstanceMethod(cdl, @selector(reloadContacts));
        if (rm && method_getImplementation(rm) != (IMP)WAReloadContactsIMP) {
            gOrigContactsReload = method_getImplementation(rm);
            method_setImplementation(rm, (IMP)WAReloadContactsIMP);
            WADiagLog(@"密友·已 hook ContactsDataLogic reloadContacts");
        }
    }
    // 启动后兜底：刷一次会话列表，并取消 v1.10.0 遗留的「密友置顶」记录
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self clearFavoriteTop];
        [self refreshMainSessionList];
    });
}

+ (void)refreshContactViews {
    void (^work)(void) = ^{
        @try {
            NSArray *logics = gWAContactLogics ? [[gWAContactLogics allObjects] copy] : @[];
            for (id logic in logics) {
                if ([logic respondsToSelector:@selector(reloadContacts)]) {
                    ((void (*)(id, SEL))objc_msgSend)(logic, @selector(reloadContacts));
                }
                if ([logic respondsToSelector:NSSelectorFromString(@"m_delegate")]) {
                    id del = ((id (*)(id, SEL))objc_msgSend)(logic, NSSelectorFromString(@"m_delegate"));
                    if (del) {
                        if (!gWAContactDelegates) gWAContactDelegates = [NSHashTable weakObjectsHashTable];
                        [gWAContactDelegates addObject:del];
                    }
                }
            }
            NSArray *delegates = gWAContactDelegates ? [[gWAContactDelegates allObjects] copy] : @[];
            for (id d in delegates) {
                if ([d respondsToSelector:@selector(onContactsDataChange)]) {
                    ((void (*)(id, SEL))objc_msgSend)(d, @selector(onContactsDataChange));
                }
            }
            if (logics.count || delegates.count) {
                WADiagLog(@"密友·已刷新通讯录视图(数据逻辑 %lu 个, 视图 %lu 个)", (unsigned long)logics.count, (unsigned long)delegates.count);
            }
        } @catch (NSException *e) {
            WADiagLog(@"密友·刷新通讯录视图异常: %@", e.reason);
        }
    };
    if ([NSThread isMainThread]) work(); else dispatch_async(dispatch_get_main_queue(), work);
}

+ (void)refreshMainSessionList {
    [self invalidateHiddenCache];
    [self clearFavoriteTop];
    id mgr = WAFindService(@"MainSessionMgr");
    if (!mgr) {
        WADiagLog(@"密友·未找到 MainSessionMgr 服务，无法刷新会话列表");
        return;
    }
    @try {
        // 宿主 onNeedReload 走的就是 updateMainSessionListNotify:YES：
        // 1) rebuildMainSessions 会逐条询问 +[MainSessionMgr canShowInMainFrame:]；
        // 2) 随后 callExtension:selector:onMainSessionReload 通知 MainFrameLogicController
        //    调用 reloadSessions 重载会话列表 UI。
        // 若只调 updateMainSessionList（内部传 0），不会发 onMainSessionReload，
        // 搜索结果/会话列表页面会停留在旧的隐藏态，所以这里必须传 YES。
        if ([mgr respondsToSelector:@selector(updateMainSessionListNotify:)]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(mgr, @selector(updateMainSessionListNotify:), YES);
        } else if ([mgr respondsToSelector:@selector(updateMainSessionList)]) {
            ((void (*)(id, SEL))objc_msgSend)(mgr, @selector(updateMainSessionList));
        } else if ([mgr respondsToSelector:@selector(rebuildMainSessions)]) {
            ((void (*)(id, SEL))objc_msgSend)(mgr, @selector(rebuildMainSessions));
        }
        WADiagLog(@"密友·已刷新会话列表(隐藏 %lu 个)", (unsigned long)[[self effectiveHiddenSessions] count]);
    } @catch (NSException *e) {
        WADiagLog(@"密友·刷新会话列表异常: %@", e.reason);
    }
    @try { [WAUnreadGuard clearHiddenUnreadCounts]; } @catch (NSException *e) {}
    [self refreshContactViews];
}

+ (id)favoriteTopTarget {
    Class centerCls = objc_getClass("MMServiceCenter");
    if (!centerCls) return nil;
    NSArray<NSString *> *names = @[@"MMNewSessionMgr", @"MMSessionMgr"];
    @try {
        id center = ((id (*)(id, SEL))objc_msgSend)(centerCls, @selector(defaultCenter));
        if (!center) return nil;
        for (NSString *name in names) {
            Class cls = objc_getClass(name.UTF8String);
            if (!cls) continue;
            id svc = [center getService:cls];
            if (svc && ([svc respondsToSelector:@selector(TopSessionByName:)] ||
                        [svc respondsToSelector:@selector(UntopSessionByName:)])) return svc;
        }
    } @catch (NSException *e) {}
    return nil;
}

// 密友 = 隐藏聊天，不置顶。v1.10.0 曾把密友会话置顶（TopSessionByName:），
// 这里把密友列表里的会话逐一取消置顶（每个会话每次进程启动只调一次）。
+ (void)clearFavoriteTop {
    NSArray<NSString *> *favs = WAConfig.shared.vaultFavoriteSessions;
    if (!favs.count) return;
    @synchronized (self) {
        if (!gWAUntoppedSessions) gWAUntoppedSessions = [NSMutableSet set];
    }
    id mgr = nil;
    for (NSString *sid in favs) {
        if (!sid.length) continue;
        BOOL done = NO;
        @synchronized (self) { done = [gWAUntoppedSessions containsObject:sid]; }
        if (done) continue;
        if (!mgr) mgr = [self favoriteTopTarget];
        if (!mgr || ![mgr respondsToSelector:@selector(UntopSessionByName:)]) {
            WADiagLog(@"密友·未找到支持 UntopSessionByName: 的会话管理服务，跳过取消置顶");
            return;
        }
        @try {
            ((void (*)(id, SEL, NSString *))objc_msgSend)(mgr, @selector(UntopSessionByName:), sid);
            @synchronized (self) { [gWAUntoppedSessions addObject:sid]; }
            WADiagLog(@"密友·取消置顶 %@ (%@)", sid, NSStringFromClass([mgr class]));
        } @catch (NSException *e) {
            WADiagLog(@"密友·取消置顶失败 %@: %@", sid, e.reason);
            @synchronized (self) { [gWAUntoppedSessions addObject:sid]; }
        }
    }
}

@end
