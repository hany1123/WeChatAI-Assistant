// 密友/隐藏会话未读角标清零。
// 8.0.81 宿主链路：MMNewSessionMgr -ChangeSessionUnReadCount:to: 更新 MMSessionInfo.m_uUnReadCount，
// -recountUnReadCount(AndFireExtension) 汇总总未读并回调 onSessionTotalUnreadCountChange: 刷新
// Tab 红点/应用图标角标；通话记录/消息写入隐藏会话后宿主还会走 OnAddMsgListForSession 更新未读。
// 我们做两层：1) hook ChangeSessionUnReadCount:to: 对隐藏会话强制 0；
// 2) 收到任意新消息/通话记录后延时多次主动清零并触发宿主重算角标。
#import "WAUnreadGuard.h"
#import "WAConfig.h"
#import "WAFriendVault.h"
#include <stdint.h>

static IMP gWAUnreadOrigChange = NULL;
static BOOL gWAUnreadInstalled = NO;

static id WAUnreadFindService(NSString *className) {
    Class cls = objc_getClass(className.UTF8String);
    if (!cls) return nil;
    Class centerCls = objc_getClass("MMServiceCenter");
    if (centerCls) {
        @try {
            id center = ((id (*)(id, SEL))objc_msgSend)(centerCls, sel_registerName("defaultCenter"));
            if (center) {
                id svc = ((id (*)(id, SEL, id))objc_msgSend)(center, sel_registerName("getService:"), cls);
                if (svc) return svc;
            }
        } @catch (NSException *e) {}
    }
    @try {
        if ([cls respondsToSelector:sel_registerName("sharedInstance")]) {
            return ((id (*)(id, SEL))objc_msgSend)(cls, sel_registerName("sharedInstance"));
        }
    } @catch (NSException *e) {}
    return nil;
}

static NSString *WAUnreadSessionId(id obj) {
    if (!obj) return nil;
    if ([obj isKindOfClass:[NSString class]]) return (NSString *)obj;
    @try {
        id v = [obj valueForKey:@"m_nsUserName"];
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) return v;
    } @catch (NSException *e) {}
    @try {
        SEL s = sel_registerName("mainSession");
        if ([obj respondsToSelector:s]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(obj, s);
            if (inner && inner != obj) return WAUnreadSessionId(inner);
        }
    } @catch (NSException *e) {}
    @try {
        id v = [obj valueForKey:@"mainSession"];
        if (v && v != obj) return WAUnreadSessionId(v);
    } @catch (NSException *e) {}
    return nil;
}

static unsigned int WAUnreadCountOfSession(id session) {
    if (!session) return 0;
    @try {
        SEL s = sel_registerName("m_uUnReadCount");
        if ([session respondsToSelector:s]) {
            return ((unsigned int (*)(id, SEL))objc_msgSend)(session, s);
        }
    } @catch (NSException *e) {}
    @try {
        id v = [session valueForKey:@"m_uUnReadCount"];
        if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v unsignedIntValue];
    } @catch (NSException *e) {}
    return 0;
}

static void WAUnreadSetSessionCountZero(id session) {
    if (!session) return;
    @try {
        SEL setter = sel_registerName("setM_uUnReadCount:");
        if ([session respondsToSelector:setter]) {
            ((void (*)(id, SEL, unsigned int))objc_msgSend)(session, setter, 0u);
            return;
        }
    } @catch (NSException *e) {}
    @try {
        [session setValue:@0 forKey:@"m_uUnReadCount"];
    } @catch (NSException *e) {}
}

static BOOL WAUnreadIsHidden(NSString *sid) {
    if (!sid.length) return NO;
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    return hidden.count && [hidden containsObject:sid];
}

// 宿主 -ChangeSessionUnReadCount:to: 的真实参数是 (NSString *userName, unsigned int count)
static void WAUnreadChangeIMP(id self, SEL _cmd, id userName, uintptr_t count) {
    NSString *sid = WAUnreadSessionId(userName);
    if (sid.length && count != 0 && WAUnreadIsHidden(sid)) {
        WADiagLog(@"密友·清零隐藏会话未读(ChangeSessionUnReadCount): %@ %lu -> 0", sid, (unsigned long)count);
        count = 0;
    }
    if (gWAUnreadOrigChange) {
        ((void (*)(id, SEL, id, uintptr_t))gWAUnreadOrigChange)(self, _cmd, userName, count);
    }
}

static NSUInteger WAUnreadClearOnMain(BOOL forceFire) {
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    if (!hidden.count) return 0;
    id mgr = WAUnreadFindService(@"MMNewSessionMgr");
    if (!mgr) return 0;
    NSUInteger changed = 0;
    NSArray *sessions = nil;
    @try {
        SEL listSel = sel_registerName("GetSessionInfoList");
        if ([mgr respondsToSelector:listSel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(mgr, listSel);
            if ([v isKindOfClass:[NSArray class]]) sessions = v;
        }
    } @catch (NSException *e) {}
    if (sessions) {
        for (id item in sessions) {
            NSString *sid = WAUnreadSessionId(item);
            if (!sid.length || ![hidden containsObject:sid]) continue;
            unsigned int cnt = WAUnreadCountOfSession(item);
            if (cnt == 0) continue;
            @try {
                SEL setSel = sel_registerName("ChangeSessionUnReadCount:to:");
                if ([mgr respondsToSelector:setSel]) {
                    ((void (*)(id, SEL, id, uintptr_t))objc_msgSend)(mgr, setSel, sid, (uintptr_t)0);
                }
            } @catch (NSException *e) {}
            if (WAUnreadCountOfSession(item) != 0) WAUnreadSetSessionCountZero(item);
            changed++;
            WADiagLog(@"密友·已清除隐藏会话未读: %@ (%u -> 0)", sid, cnt);
        }
    }
    if (changed || forceFire) {
        @try {
            SEL fireSel = sel_registerName("recountUnReadCountAndFireExtension");
            if ([mgr respondsToSelector:fireSel]) {
                ((void (*)(id, SEL))objc_msgSend)(mgr, fireSel);
            }
        } @catch (NSException *e) {
            WADiagLog(@"密友·刷新未读角标异常: %@", e.reason);
        }
    }
    return changed;
}

@implementation WAUnreadGuard

+ (void)install {
    if (gWAUnreadInstalled) return;
    gWAUnreadInstalled = YES;
    Class cls = objc_getClass("MMNewSessionMgr");
    if (cls) {
        SEL sel = sel_registerName("ChangeSessionUnReadCount:to:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WAUnreadChangeIMP) {
                gWAUnreadOrigChange = orig;
                method_setImplementation(m, (IMP)WAUnreadChangeIMP);
                WADiagLog(@"密友·已 hook MMNewSessionMgr ChangeSessionUnReadCount:to: enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 ChangeSessionUnReadCount:to: (enc=%s)", enc ?: "nil");
            }
        } else {
            WADiagLog(@"密友·MMNewSessionMgr 无 ChangeSessionUnReadCount:to:，角标清零降级为延时清理");
        }
    } else {
        WADiagLog(@"密友·未找到 MMNewSessionMgr，隐藏会话角标可能无法清零");
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self clearHiddenUnreadCounts];
    });
}

+ (NSUInteger)clearHiddenUnreadCounts {
    if ([NSThread isMainThread]) return WAUnreadClearOnMain(NO);
    __block NSUInteger n = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{
        n = WAUnreadClearOnMain(NO);
    });
    return n;
}

+ (void)scheduleClearSoon {
    if (!WAConfig.shared.vaultEnabled) return;
    // 新消息/通话记录写入会话后，宿主可能同步或稍后更新未读；0.15s / 0.8s / 1.8s 三次兜底
    const double delays[] = {0.15, 0.8, 1.8};
    for (int i = 0; i < 3; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delays[i] * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @try { WAUnreadClearOnMain(NO); }
            @catch (NSException *e) { WADiagLog(@"密友·延时清零未读异常: %@", e.reason); }
        });
    }
}

@end
