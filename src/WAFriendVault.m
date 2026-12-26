// 密友 / 隐藏会话：对照 MiYou.dylib 的 mHideFriendList / mHideRoomList / filterSessionList /
// hideSession: / rebuildMainSessions / updateMainSessionList / TopSessionByName: 取证。
// 8.0.75 真实宿主结构：会话总表在 MainSessionMgr（MMUserService），字段
// _topSessions / _normalSessions / _allTopSessions（元素为 MainSessionInfoItem，内含 mainSession ->
// MMSessionInfo，m_nsUserName 为会话 id）；置顶接口 TopSessionByName: 在 MMNewSessionMgr（旧版为 MMSessionMgr）。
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

static void WAFilterMainSessionMgr(id mgr) {
    if (gWVFiltering || !mgr) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultHideEnabled || !cfg.vaultHiddenSessions.count) return;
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
                if (sid.length && [cfg.vaultHiddenSessions containsObject:sid]) [toRemove addObject:item];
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
            WADiagLog(@"密友·本次共从主会话表移除 %ld 个隐藏会话", (long)totalRemoved);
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
