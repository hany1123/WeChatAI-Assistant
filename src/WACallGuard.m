// 密友音视频通话自动挂断 + 挂断自动回复（对齐原版密友「音视频挂断设置」）。
// 8.0.81 宿主调用链（反汇编确认）：
//   VoIPInvitationService -handleInvitationInfo:withTalkingRoomID:talkingRoomKey:  (来电进入)
//     -> 创建/显示 VoIPInvitationViewController（self.viewController，含 info）
//   VoIPInvitationViewController -hangup -> -hangupManually:1 -> delegate
//     -> VoIPInvitationService -voIPInvitationViewController:didHangupWithInfo:manually:
//     -> -rejectInvitationWithInfo: -> VOIPMessageMgr -voIPInvitationServiceDidRejectWithInfo:
//     -> voIPRequestAnswerAboutRejectWithDelegate:roomID:roomKey:contact:forceToVoice:
// 所以自动挂断直接调用当前来电界面的 -hangup，等价于用户点挂断；若界面不存在则退回
// -rejectInvitationWithInfo: 发拒绝信令。仅对隐藏态下的密友/密群/隐藏会话生效，
// 临时解锁密友期间不自动挂断。
#import "WACallGuard.h"
#import "WAConfig.h"
#import "WAFriendVault.h"
#import "WACore.h"
#include <stdint.h>

typedef BOOL (*WAHandleInviteIMP)(id, SEL, id, uint64_t, uint64_t);

static IMP gWACallOrigHandleInvite = NULL;
static IMP gWACallOrigAccept1 = NULL;
static IMP gWACallOrigAccept2 = NULL;
static IMP gWACallOrigCancel = NULL;
static NSMutableDictionary<NSString *, NSNumber *> *gWACallPending = nil;
static long long gWACallTokenSeq = 0;

static id WACallMsg0(id obj, const char *selName) {
    if (!obj) return nil;
    SEL s = sel_registerName(selName);
    if (![obj respondsToSelector:s]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, s);
}

static unsigned long long WACallRoomIdOf(id obj) {
    if (!obj) return 0;
    SEL s = sel_registerName("roomID");
    if (![obj respondsToSelector:s]) return 0;
    return ((unsigned long long (*)(id, SEL))objc_msgSend)(obj, s);
}

static NSString *WACallSessionIdForInfo(id info) {
    if (!info) return nil;
    NSString *sid = nil;
    @try {
        id contact = WACallMsg0(info, "contact");
        if (contact) {
            sid = [WAFriendVault sessionIdFromObject:contact];
            if (!sid.length) {
                id v = WACallMsg0(contact, "m_nsUsrName");
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) sid = v;
            }
            if (!sid.length) {
                @try {
                    id v = [contact valueForKey:@"m_nsUsrName"];
                    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) sid = v;
                } @catch (NSException *e) {}
            }
        }
    } @catch (NSException *e) {}
    if (!sid.length) {
        @try {
            id mono = WACallMsg0(info, "monoMsg");
            id v = WACallMsg0(mono, "m_fromUser");
            if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) sid = v;
        } @catch (NSException *e) {}
    }
    return sid;
}

static BOOL WACallIsVideoInfo(id info) {
    @try {
        id mono = WACallMsg0(info, "monoMsg");
        if (mono) {
            SEL s = sel_registerName("isVideo");
            if ([mono respondsToSelector:s]) {
                return ((BOOL (*)(id, SEL))objc_msgSend)(mono, s);
            }
            SEL ms = sel_registerName("m_mode");
            if ([mono respondsToSelector:ms]) {
                int mode = ((int (*)(id, SEL))objc_msgSend)(mono, ms);
                return mode == 0;
            }
        }
        SEL rs = sel_registerName("roomType");
        if ([info respondsToSelector:rs]) {
            // roomType 无法确定时按语音处理，日志中仍记录原始值供排查
            long long rt = ((long long (*)(id, SEL))objc_msgSend)(info, rs);
            (void)rt;
        }
    } @catch (NSException *e) {}
    return NO;
}

static void WACallPendingRemove(NSString *key) {
    if (!key.length || !gWACallPending) return;
    @synchronized (gWACallPending) {
        [gWACallPending removeObjectForKey:key];
    }
}

static void WACallPendingClearAll(void) {
    if (!gWACallPending) return;
    @synchronized (gWACallPending) {
        [gWACallPending removeAllObjects];
    }
}

static id WACallDefaultService(void) {
    Class cls = objc_getClass("VoIPInvitationService");
    if (!cls) return nil;
    SEL s = sel_registerName("defaultService");
    if (![cls respondsToSelector:s]) return nil;
    @try {
        return ((id (*)(id, SEL))objc_msgSend)((id)cls, s);
    } @catch (NSException *e) { return nil; }
}

static void WACallSendHangupReply(NSString *sid, NSString *text) {
    if (!sid.length || !text.length) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultCallAutoReplyEnabled) {
        WADiagLog(@"密友·自动回复取消(挂断自动回复已关闭)");
        return;
    }
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    if (!hidden.count || ![hidden containsObject:sid]) {
        WADiagLog(@"密友·自动回复取消(当前非隐藏态或已移出密友): %@", sid);
        return;
    }
    WADiagLog(@"密友·发送挂断自动回复: %@ -> %@", sid, text);
    [[WACore shared] sendText:text toSession:sid];
    WADiagLog(@"密友·已发送挂断自动回复: %@", sid);
}

static void WACallScheduleReply(NSString *sid) {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultCallAutoReplyEnabled) return;
    NSString *text = [cfg.vaultCallReplyText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        WADiagLog(@"密友·挂断自动回复跳过(回复内容为空)");
        return;
    }
    NSInteger d = cfg.vaultCallReplyDelay;
    if (d < 0) d = 0;
    if (d > 60) d = 60;
    WADiagLog(@"密友·挂断自动回复已安排: %ld 秒后发给 %@", (long)d, sid);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            WACallSendHangupReply(sid, text);
        } @catch (NSException *e) {
            WADiagLog(@"密友·挂断自动回复异常: %@", e.reason);
        }
    });
}

static void WACallFireAutoHangup(id savedInfo, NSString *sid, unsigned long long rid, BOOL isVideo) {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultCallHangupEnabled) {
        WADiagLog(@"密友·自动挂断取消(已关闭自动挂断)");
        return;
    }
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    if (!hidden.count || ![hidden containsObject:sid]) {
        WADiagLog(@"密友·自动挂断取消(当前非隐藏态或已移出密友): %@", sid);
        return;
    }
    id svc = WACallDefaultService();
    if (!svc) {
        WADiagLog(@"密友·自动挂断失败: VoIPInvitationService 不可用");
        return;
    }
    id vc = WACallMsg0(svc, "viewController");
    id curInfo = vc ? WACallMsg0(vc, "info") : nil;
    unsigned long long curRid = WACallRoomIdOf(curInfo);
    if (curInfo && rid && curRid && curRid != rid) {
        WADiagLog(@"密友·自动挂断跳过(来电已变更 roomID=%llu)", curRid);
        return;
    }
    id accepted = WACallMsg0(svc, "acceptedInvitationInfo");
    if (accepted) {
        WADiagLog(@"密友·自动挂断跳过(来电已接通)");
        return;
    }
    SEL hangSel = sel_registerName("hangup");
    if (vc && [vc respondsToSelector:hangSel]) {
        ((void (*)(id, SEL))objc_msgSend)(vc, hangSel);
        WADiagLog(@"密友·已自动挂断来电: 来自=%@ 类型=%@ roomID=%llu", sid, isVideo ? @"视频" : @"语音", rid);
    } else {
        SEL rejSel = sel_registerName("rejectInvitationWithInfo:");
        id target = curInfo ?: savedInfo;
        if (target && [svc respondsToSelector:rejSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(svc, rejSel, target);
            WADiagLog(@"密友·已自动拒绝来电: 来自=%@ 类型=%@ roomID=%llu", sid, isVideo ? @"视频" : @"语音", rid);
        } else {
            WADiagLog(@"密友·自动挂断失败: 未找到可用的挂断/拒绝入口");
            return;
        }
    }
    WACallScheduleReply(sid);
}

static void WACallEvaluateInvitation(id service, id info, uint64_t argRoomID) {
    @try {
        WAConfig *cfg = WAConfig.shared;
        NSString *sid = WACallSessionIdForInfo(info);
        BOOL isVideo = WACallIsVideoInfo(info);
        unsigned long long rid = WACallRoomIdOf(info);
        if (!rid) rid = argRoomID;
        NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
        BOOL isHidden = sid.length && hidden.count && [hidden containsObject:sid];
        WADiagLog(@"密友·收到来电邀请: 来自=%@ 类型=%@ 密友=%@ 自动挂断=%@ 延时=%lds roomID=%llu",
                  sid.length ? sid : @"未知", isVideo ? @"视频" : @"语音",
                  isHidden ? @"是" : @"否", cfg.vaultCallHangupEnabled ? @"开" : @"关",
                  (long)cfg.vaultCallHangupDelay, rid);
        if (!sid.length || !isHidden) return;
        if (!cfg.vaultCallHangupEnabled) return;

        NSInteger delaySec = cfg.vaultCallHangupDelay;
        if (delaySec < 0) delaySec = 0;
        if (delaySec > 30) delaySec = 30;
        if (!gWACallPending) gWACallPending = [NSMutableDictionary dictionary];
        long long token = ++gWACallTokenSeq;
        NSString *key = rid ? [NSString stringWithFormat:@"%llu", rid] : sid;
        @synchronized (gWACallPending) {
            gWACallPending[key] = @(token);
        }
        WADiagLog(@"密友·来电命中密友: %@ 将于 %ld 秒后自动挂断(类型=%@)", sid, (long)delaySec, isVideo ? @"视频" : @"语音");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @try {
                NSNumber *cur = nil;
                @synchronized (gWACallPending) { cur = gWACallPending[key]; }
                if (!cur || cur.longLongValue != token) return;
                WACallPendingRemove(key);
                WACallFireAutoHangup(info, sid, rid, isVideo);
            } @catch (NSException *e) {
                WADiagLog(@"密友·自动挂断异常: %@", e.reason);
            }
        });
    } @catch (NSException *e) {
        WADiagLog(@"密友·来电处理异常: %@", e.reason);
    }
}

// 宿主 -handleInvitationInfo:withTalkingRoomID:talkingRoomKey: 的真实类型编码是
// B40@0:8@16Q24Q32（返回 BOOL），必须原样转发返回值，不能按 void 处理。
static BOOL WACallHandleInviteIMP(id self, SEL _cmd, id info, uint64_t roomID, uint64_t roomKey) {
    BOOL ret = NO;
    if (gWACallOrigHandleInvite) {
        ret = ((WAHandleInviteIMP)gWACallOrigHandleInvite)(self, _cmd, info, roomID, roomKey);
    }
    if (ret) {
        WACallEvaluateInvitation(self, info, roomID);
    }
    return ret;
}

static void WACallAccept1IMP(id self, SEL _cmd, id info) {
    WACallPendingClearAll();
    if (gWACallOrigAccept1) {
        ((void (*)(id, SEL, id))gWACallOrigAccept1)(self, _cmd, info);
    }
}

static void WACallAccept2IMP(id self, SEL _cmd, id info, BOOL needCloseCamera) {
    WACallPendingClearAll();
    if (gWACallOrigAccept2) {
        ((void (*)(id, SEL, id, BOOL))gWACallOrigAccept2)(self, _cmd, info, needCloseCamera);
    }
}

// -handleCancelMonoMsgWithRoomID:roomKey:fromUserName: 在宿主里返回 BOOL（B40@0:8Q16q24@32）
static BOOL WACallCancelIMP(id self, SEL _cmd, uint64_t roomID, uint64_t roomKey, id fromUser) {
    WACallPendingClearAll();
    if (gWACallOrigCancel) {
        return ((BOOL (*)(id, SEL, uint64_t, uint64_t, id))gWACallOrigCancel)(self, _cmd, roomID, roomKey, fromUser);
    }
    return NO;
}

@implementation WACallGuard

+ (void)install {
    Class cls = objc_getClass("VoIPInvitationService");
    if (!cls) {
        WADiagLog(@"密友·未找到 Voip 通话类（自动挂断不可用）");
        return;
    }
    BOOL any = NO;
    {
        SEL sel = sel_registerName("handleInvitationInfo:withTalkingRoomID:talkingRoomKey:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && (enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallHandleInviteIMP) {
                gWACallOrigHandleInvite = orig;
                method_setImplementation(m, (IMP)WACallHandleInviteIMP);
                any = YES;
                WADiagLog(@"密友·已 hook VoIPInvitationService handleInvitationInfo:withTalkingRoomID:talkingRoomKey: enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 handleInvitationInfo (enc=%s)", enc ?: "nil");
            }
        } else {
            WADiagLog(@"密友·VoIPInvitationService 无 handleInvitationInfo，来电自动挂断不可用");
        }
    }
    {
        SEL sel = sel_registerName("acceptInvitationWithInfo:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallAccept1IMP) {
                gWACallOrigAccept1 = orig;
                method_setImplementation(m, (IMP)WACallAccept1IMP);
            }
        }
    }
    {
        SEL sel = sel_registerName("acceptInvitationWithInfo:needCloseCamera:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallAccept2IMP) {
                gWACallOrigAccept2 = orig;
                method_setImplementation(m, (IMP)WACallAccept2IMP);
            }
        }
    }
    {
        SEL sel = sel_registerName("handleCancelMonoMsgWithRoomID:roomKey:fromUserName:");
        Method m = class_getInstanceMethod(cls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && (enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallCancelIMP) {
                gWACallOrigCancel = orig;
                method_setImplementation(m, (IMP)WACallCancelIMP);
            }
        }
    }
    if (any) {
        WADiagLog(@"密友·已 hook 来电自动挂断");
    }
}

@end
