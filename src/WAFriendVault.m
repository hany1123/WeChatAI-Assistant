// 密友 / 隐藏会话：对齐 MiYou 的密友功能（密友列表、密群列表、隐藏会话、解锁密码）。
// 8.0.75 真实宿主结构：会话总表在 MainSessionMgr（MMUserService），字段
// _topSessions / _normalSessions / _allTopSessions（元素为 MainSessionInfoItem，内含 mainSession ->
// MMSessionInfo，m_nsUserName 为会话 id）；置顶接口 TopSessionByName: 在 MMNewSessionMgr（旧版为 MMSessionMgr）；
// 好友列表来自 CContactMgr -getContactList:contactType:（listType=1, contactType=0）。
// 安全边界：只在宿主重建会话列表后过滤其已有的可变数组；不构造宿主 cell、不替换 ivar 类型、
// 不 hook 系统类、不实现批量群发 / 自动抢红包 / 改步数位置等高风险模块。
#import "WAFriendVault.h"
#import "WAConfig.h"

static IMP gOrigRebuildMainSessions = NULL;
static IMP gOrigUpdateMainSessionList = NULL;
static BOOL gWVFiltering = NO;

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

static void WAFilterMainSessionMgr(id mgr) {
    if (gWVFiltering || !mgr) return;
    NSSet<NSString *> *hiddenSet = [WAFriendVault effectiveHiddenSessions];
    if (!hiddenSet.count) return;
    gWVFiltering = YES;
    @try {
        Class cls = [mgr class];
        NSArray<NSString *> *names = @[@"_topSessions", @"_normalSessions", @"_allTopSessions"];
        NSInteger totalRemoved = 0;
        BOOL removedTop = NO;
        for (NSString *name in names) {
            Ivar iv = class_getInstanceVariable(cls, name.UTF8String);
            if (!iv) continue;
            id val = nil;
            @try { val = object_getIvar(mgr, iv); } @catch (NSException *e) { continue; }
            if (![val isKindOfClass:[NSMutableArray class]]) continue;
            NSMutableArray *arr = (NSMutableArray *)val;
            if (!arr.count) continue;
            NSMutableArray *toRemove = [NSMutableArray array];
            for (id item in [arr copy]) {
                NSString *sid = [WAFriendVault sessionIdFromObject:item];
                if (sid.length && [hiddenSet containsObject:sid]) [toRemove addObject:item];
            }
            if (toRemove.count) {
                [arr removeObjectsInArray:toRemove];
                totalRemoved += (NSInteger)toRemove.count;
                if ([name isEqualToString:@"_topSessions"] || [name isEqualToString:@"_allTopSessions"]) removedTop = YES;
                WADiagLog(@"密友·会话数组 %@ 过滤 %lu 项", name, (unsigned long)toRemove.count);
            }
        }
        if (removedTop && [mgr respondsToSelector:@selector(setTotalTopSessionCount:)]) {
            Ivar topIv = class_getInstanceVariable(cls, "_topSessions");
            id tops = topIv ? object_getIvar(mgr, topIv) : nil;
            if ([tops isKindOfClass:[NSArray class]]) {
                @try {
                    ((void (*)(id, SEL, long long))objc_msgSend)(mgr, @selector(setTotalTopSessionCount:), (long long)[(NSArray *)tops count]);
                } @catch (NSException *e) {}
            }
        }
        if (totalRemoved) {
            WADiagLog(@"密友·本次共从主会话表移除 %ld 个会话", (long)totalRemoved);
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·会话列表过滤异常: %@", e.reason);
    } @finally {
        gWVFiltering = NO;
    }
}

static BOOL WAHasOwnInstanceMethod(Class cls, SEL sel) {
    unsigned int cnt = 0;
    Method *ms = class_copyMethodList(cls, &cnt);
    BOOL found = NO;
    for (unsigned int i = 0; i < cnt; i++) {
        if (method_getName(ms[i]) == sel) { found = YES; break; }
    }
    free(ms);
    return found;
}

static void WARebuildMainSessionsIMP(id self, SEL _cmd) {
    if (gOrigRebuildMainSessions) ((void (*)(id, SEL))gOrigRebuildMainSessions)(self, _cmd);
    WAFilterMainSessionMgr(self);
}

static void WAUpdateMainSessionListIMP(id self, SEL _cmd) {
    if (gOrigUpdateMainSessionList) ((void (*)(id, SEL))gOrigUpdateMainSessionList)(self, _cmd);
    WAFilterMainSessionMgr(self);
}

@interface WAFriendVault ()
+ (id)favoriteTopTarget;
@end

@implementation WAFriendVault

+ (NSString *)sessionIdFromObject:(id)obj {
    return WASessionIdFromObjectDepth(obj, 0);
}

+ (NSSet<NSString *> *)effectiveHiddenSessions {
    WAConfig *cfg = WAConfig.shared;
    NSMutableSet<NSString *> *set = [NSMutableSet set];
    if (cfg.vaultHideEnabled) [set addObjectsFromArray:cfg.vaultHiddenSessions];
    if (cfg.vaultEnabled) {
        [set addObjectsFromArray:cfg.vaultFavoriteSessions];
        [set addObjectsFromArray:cfg.vaultFavoriteGroups];
    }
    return set;
}

+ (NSArray<NSDictionary *> *)friendsForPicker {
    id mgr = WAContactMgrService();
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    if (mgr && [mgr respondsToSelector:@selector(getContactList:contactType:)]) {
        NSArray *list = nil;
        @try {
            list = ((id (*)(id, SEL, unsigned int, unsigned int))objc_msgSend)(mgr, @selector(getContactList:contactType:), 1u, 0u);
        } @catch (NSException *e) {
            WADiagLog(@"密友·读取好友列表异常: %@", e.reason);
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
        @try {
            list = ((id (*)(id, SEL, unsigned int, unsigned int))objc_msgSend)(mgr, @selector(getContactList:contactType:), 2u, 0u);
        } @catch (NSException *e) {}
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
    } else {
        SEL rebuildSel = @selector(rebuildMainSessions);
        if (WAHasOwnInstanceMethod(cls, rebuildSel)) {
            Method m = class_getInstanceMethod(cls, rebuildSel);
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WARebuildMainSessionsIMP) {
                gOrigRebuildMainSessions = orig;
                class_replaceMethod(cls, rebuildSel, (IMP)WARebuildMainSessionsIMP, enc);
                WADiagLog(@"密友·已 hook MainSessionMgr rebuildMainSessions");
            } else {
                WADiagLog(@"密友·跳过 rebuildMainSessions (签名 %s)", enc ?: "nil");
            }
        }
        SEL updateSel = @selector(updateMainSessionList);
        if (WAHasOwnInstanceMethod(cls, updateSel)) {
            Method m = class_getInstanceMethod(cls, updateSel);
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WAUpdateMainSessionListIMP) {
                gOrigUpdateMainSessionList = orig;
                class_replaceMethod(cls, updateSel, (IMP)WAUpdateMainSessionListIMP, enc);
                WADiagLog(@"密友·已 hook MainSessionMgr updateMainSessionList");
            } else {
                WADiagLog(@"密友·跳过 updateMainSessionList (签名 %s)", enc ?: "nil");
            }
        }
        if (!gOrigRebuildMainSessions && !gOrigUpdateMainSessionList) {
            WADiagLog(@"密友·未找到宿主会话重建方法，隐藏会话不生效");
        }
    }
    if (WAConfig.shared.vaultTopEnabled) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self applyFavoriteTop];
        });
    }
}

+ (void)refreshMainSessionList {
    id mgr = WAFindService(@"MainSessionMgr");
    if (!mgr) {
        WADiagLog(@"密友·未找到 MainSessionMgr 服务，无法刷新会话列表");
        return;
    }
    @try {
        if ([mgr respondsToSelector:@selector(updateMainSessionList)]) {
            ((void (*)(id, SEL))objc_msgSend)(mgr, @selector(updateMainSessionList));
        }
        WAFilterMainSessionMgr(mgr);
        if ([mgr respondsToSelector:@selector(onNeedReload)]) {
            ((void (*)(id, SEL))objc_msgSend)(mgr, @selector(onNeedReload));
        }
        WADiagLog(@"密友·已请求刷新会话列表");
    } @catch (NSException *e) {
        WADiagLog(@"密友·刷新会话列表异常: %@", e.reason);
    }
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
            if (svc && [svc respondsToSelector:@selector(TopSessionByName:)]) return svc;
        }
    } @catch (NSException *e) {}
    return nil;
}

+ (void)applyFavoriteTop {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultFavoriteSessions.count) return;
    id mgr = [self favoriteTopTarget];
    if (!mgr) {
        WADiagLog(@"密友·未找到支持 TopSessionByName: 的会话管理服务（MMNewSessionMgr/MMSessionMgr），跳过置顶");
        return;
    }
    SEL topSel = @selector(TopSessionByName:);
    NSMutableArray<NSString *> *done = [NSMutableArray array];
    for (NSString *sid in cfg.vaultFavoriteSessions) {
        @try {
            ((void (*)(id, SEL, NSString *))objc_msgSend)(mgr, topSel, sid);
            [done addObject:sid];
        } @catch (NSException *e) {
            WADiagLog(@"密友·置顶失败 %@: %@", sid, e.reason);
        }
    }
    if (done.count) {
        WADiagLog(@"密友·置顶会话 %@ (%@)", done, NSStringFromClass([mgr class]));
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshMainSessionList]; });
    }
}

@end
