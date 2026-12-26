// 密友 / 隐藏会话：对照 MiYou.dylib 的 mHideFriendList / mHideRoomList / filterSessionList /
// hideSession: / rebuildMainSessions / updateMainSessionList / chatBoxSessions / TopSessionByName: 取证。
// 安全边界：只在宿主重建会话列表后过滤其已有的可变数组；不构造宿主 cell、不替换 ivar 类型、
// 不 hook 系统类、不实现批量群发 / 自动抢红包 / 改步数位置等高风险模块。
#import "WAFriendVault.h"
#import "WAConfig.h"

static IMP gOrigRebuildMainSessions = NULL;
static IMP gOrigUpdateMainSessionList = NULL;
static BOOL gWVFiltering = NO;

static void WACollectVCs(UIViewController *vc, NSMutableSet *seen, NSMutableArray *out) {
    if (!vc || [seen containsObject:vc]) return;
    [seen addObject:vc];
    [out addObject:vc];
    if ([vc isKindOfClass:[UINavigationController class]]) {
        for (UIViewController *c in ((UINavigationController *)vc).viewControllers) WACollectVCs(c, seen, out);
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        for (UIViewController *c in ((UITabBarController *)vc).viewControllers) WACollectVCs(c, seen, out);
    }
    for (UIViewController *c in vc.childViewControllers) WACollectVCs(c, seen, out);
    if (vc.presentedViewController) WACollectVCs(vc.presentedViewController, seen, out);
}

static id WAFindMainSessionVC(void) {
    Class cls = objc_getClass("NewMainSessionViewController");
    if (!cls) return nil;
    NSMutableArray *all = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        WACollectVCs(w.rootViewController, seen, all);
    }
    for (id vc in all) {
        if ([vc isKindOfClass:cls]) return vc;
    }
    return nil;
}

static void WAFilterMainSessionList(id vc) {
    if (gWVFiltering || !vc) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultHideEnabled || !cfg.vaultHiddenSessions.count) return;
    gWVFiltering = YES;
    BOOL refreshed = NO;
    @try {
        Class cls = [vc class];
        int depth = 0;
        while (cls && cls != [NSObject class] && depth < 5) {
            unsigned int cnt = 0;
            Ivar *ivars = class_copyIvarList(cls, &cnt);
            for (unsigned int i = 0; i < cnt; i++) {
                const char *enc = ivar_getTypeEncoding(ivars[i]);
                if (!enc || enc[0] != '@') continue;
                id val = nil;
                @try { val = object_getIvar(vc, ivars[i]); } @catch (NSException *e) { continue; }
                if (![val isKindOfClass:[NSMutableArray class]]) continue;
                NSMutableArray *arr = (NSMutableArray *)val;
                if (!arr.count) continue;
                BOOL looksLikeSessions = NO;
                for (id item in arr) {
                    if ([WAFriendVault sessionIdFromObject:item].length) { looksLikeSessions = YES; break; }
                }
                if (!looksLikeSessions) continue;
                NSMutableArray *toRemove = [NSMutableArray array];
                for (id item in arr) {
                    NSString *sid = [WAFriendVault sessionIdFromObject:item];
                    if (sid.length && [cfg.vaultHiddenSessions containsObject:sid]) [toRemove addObject:item];
                }
                if (toRemove.count) {
                    [arr removeObjectsInArray:toRemove];
                    WADiagLog(@"密友·隐藏会话列表过滤 %@ 移除 %lu 项",
                              [NSString stringWithUTF8String:ivar_getName(ivars[i])], (unsigned long)toRemove.count);
                    refreshed = YES;
                }
            }
            free(ivars);
            cls = class_getSuperclass(cls);
            depth++;
        }
        if (refreshed && [vc respondsToSelector:@selector(reloadTableData)]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, @selector(reloadTableData));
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
    WAFilterMainSessionList(self);
}

static void WAUpdateMainSessionListIMP(id self, SEL _cmd) {
    if (gOrigUpdateMainSessionList) ((void (*)(id, SEL))gOrigUpdateMainSessionList)(self, _cmd);
    WAFilterMainSessionList(self);
}

@implementation WAFriendVault

+ (NSString *)sessionIdFromObject:(id)obj {
    if (!obj || obj == [NSNull null]) return nil;
    if ([obj isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)obj;
        if (s.length >= 6 && s.length <= 128 &&
            ([s containsString:@"@chatroom"] || [s hasPrefix:@"wxid_"] || [s hasPrefix:@"gh_"])) return s;
        return nil;
    }
    if ([obj isKindOfClass:[NSArray class]] || [obj isKindOfClass:[NSDictionary class]] ||
        [obj isKindOfClass:[UIView class]] || [obj isKindOfClass:[NSNumber class]]) return nil;
    NSArray<NSString *> *keys = @[@"m_nsUsrName", @"m_nsChatName", @"m_nsChatRoomUserName",
                                  @"m_sessionName", @"m_nsUserName", @"userName"];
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

+ (void)install {
    Class cls = objc_getClass("NewMainSessionViewController");
    if (!cls) {
        WADiagLog(@"密友·未找到 NewMainSessionViewController，隐藏会话不生效");
        return;
    }
    SEL rebuildSel = @selector(rebuildMainSessions);
    SEL updateSel = @selector(updateMainSessionList);
    if (WAHasOwnInstanceMethod(cls, rebuildSel)) {
        Method m = class_getInstanceMethod(cls, rebuildSel);
        const char *enc = method_getTypeEncoding(m);
        IMP orig = method_getImplementation(m);
        if (enc && strncmp(enc, "v@:", 3) == 0 && orig && orig != (IMP)WARebuildMainSessionsIMP) {
            gOrigRebuildMainSessions = orig;
            class_replaceMethod(cls, rebuildSel, (IMP)WARebuildMainSessionsIMP, enc);
            WADiagLog(@"密友·已 hook rebuildMainSessions");
        } else {
            WADiagLog(@"密友·跳过 rebuildMainSessions (签名 %s)", enc ?: "nil");
        }
    }
    if (WAHasOwnInstanceMethod(cls, updateSel)) {
        Method m = class_getInstanceMethod(cls, updateSel);
        const char *enc = method_getTypeEncoding(m);
        IMP orig = method_getImplementation(m);
        if (enc && strncmp(enc, "v@:", 3) == 0 && orig && orig != (IMP)WAUpdateMainSessionListIMP) {
            gOrigUpdateMainSessionList = orig;
            class_replaceMethod(cls, updateSel, (IMP)WAUpdateMainSessionListIMP, enc);
            WADiagLog(@"密友·已 hook updateMainSessionList");
        } else {
            WADiagLog(@"密友·跳过 updateMainSessionList (签名 %s)", enc ?: "nil");
        }
    }
    if (!gOrigRebuildMainSessions && !gOrigUpdateMainSessionList) {
        WADiagLog(@"密友·未找到宿主会话重建方法，隐藏会话不生效");
    }
    if (WAConfig.shared.vaultTopEnabled) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self applyFavoriteTop];
        });
    }
}

+ (void)refreshMainSessionList {
    id vc = WAFindMainSessionVC();
    if (!vc) return;
    if ([vc respondsToSelector:@selector(reloadTableData)]) {
        ((void (*)(id, SEL))objc_msgSend)(vc, @selector(reloadTableData));
    }
    WAFilterMainSessionList(vc);
}

+ (void)applyFavoriteTop {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultFavoriteSessions.count) return;
    Class centerCls = objc_getClass("MMServiceCenter");
    Class mgrCls = objc_getClass("MMSessionMgr");
    if (!centerCls || !mgrCls) {
        WADiagLog(@"密友·未找到 MMSessionMgr，跳过置顶");
        return;
    }
    @try {
        id center = ((id (*)(id, SEL))objc_msgSend)(centerCls, @selector(defaultCenter));
        id mgr = [center getService:mgrCls];
        SEL topSel = @selector(TopSessionByName:);
        if (!mgr || ![mgr respondsToSelector:topSel]) {
            WADiagLog(@"密友·宿主不支持 TopSessionByName:");
            return;
        }
        for (NSString *sid in cfg.vaultFavoriteSessions) {
            @try {
                ((void (*)(id, SEL, NSString *))objc_msgSend)(mgr, topSel, sid);
                WADiagLog(@"密友·置顶会话 %@", sid);
            } @catch (NSException *e) {
                WADiagLog(@"密友·置顶失败 %@: %@", sid, e.reason);
            }
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·置顶流程异常: %@", e.reason);
    }
}

@end
