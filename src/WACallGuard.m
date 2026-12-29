// 密友音视频通话：隐藏来电的通知拦截 + 静默自动拒绝 + 挂断后自动回复。
// 8.0.81 宿主调用链（反汇编确认）：
//   1) 来电入口（多路兜底）：
//      - VOIPMessageMgr +handleInviteMonoMsg:(VoipMonoMsg)  ← onMonoServiceMsgHandleWithMsg: 调用
//      - VoIPInvitationService -handleInviteMonoMsg:withTalkingRoomID:talkingRoomKey:
//          -> [VoIPInvitationInfo infoWithVoipMonoMsg:scene:] -> handleInvitationInfo:...
//      - VoIPInvitationService -handleInvitationInfo:withTalkingRoomID:talkingRoomKey:
//      - VOIPMessageMgr +startVoipViewByVoipMonoMsg:
//   2) 系统通知：
//      - VoIPPushKitNotifyService -reportIncomingCallFromUser:ofType:withMsg:isPushKit:isMultitalk:
//          -> VoipCXMgr -reportIncomingCallFromUser:... / receiveCallWithUserName:...
//      - MMLocalNotificationMgr -showPushWithMessageWrap:...isFromVoipPush:
//   3) 拒绝信令：
//      VoipUIManager -Reject:withRoomId:andKey:isilink: (isilink=0 -> VOIPMgr)
//        -> VOIPMgr -Reject:withRoomId:andKey: -> SendAnswerRequestBy:AnswerType:2 forceToVoice:0
// 隐藏密友来电的处理：不展示来电界面/CallKit/本地推送，按设置延时直接向对方发拒绝信令，
// 然后延时自动回复。临时解锁密友期间不拦截。
#import "WACallGuard.h"
#import "WAConfig.h"
#import "WAFriendVault.h"
#import "WAConceal.h"
#import "WACore.h"
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef BOOL (*WAHandleInviteIMP)(id, SEL, id, uint64_t, uint64_t);

static IMP gWACallOrigHandleInvite = NULL;
static IMP gWACallOrigHandleInviteMono = NULL;
static IMP gWACallOrigAccept1 = NULL;
static IMP gWACallOrigAccept2 = NULL;
static IMP gWACallOrigCancel = NULL;
static IMP gWACallOrigMsgHandleInvite = NULL;
static IMP gWACallOrigMsgStartView = NULL;
static IMP gWACallOrigMsgOnHandle = NULL;
static IMP gWACallOrigMsgOnStart = NULL;
static IMP gWACallOrigPushKitReport = NULL;
static IMP gWACallOrigCXReport = NULL;
static IMP gWACallOrigLocalPush5 = NULL;
static IMP gWACallOrigLocalPush4 = NULL;
static IMP gWACallOrigMonoInvite = NULL;
static IMP gWACallOrigMonoLocalNotifSilent = NULL;
static IMP gWACallOrigMonoLocalNotif = NULL;
static IMP gWACallOrigOpenAudio = NULL;
static IMP gWACallOrigOpenVideo = NULL;
static IMP gWACallOrigOpenWindow = NULL;
static IMP gWACallOrigLocalNotifVoipPushInfo = NULL;
static IMP gWACallOrigMsgVoipPushInfo = NULL;
static IMP gWACallOrigPushRegistry = NULL;
static IMP gWACallOrigPushKitHandleContent = NULL;
static NSMutableDictionary<NSString *, NSNumber *> *gWACallPending = nil;   // key(roomID/sid) -> token
static NSMutableDictionary<NSString *, NSNumber *> *gWACallHandled = nil;   // 防抖 key -> 时间戳
static NSMutableDictionary<NSString *, NSNumber *> *gWACallReplied = nil;   // sid -> 上次安排挂断回复时间
static long long gWACallTokenSeq = 0;
static CFAbsoluteTime gWACallLastHiddenCall = 0;  // 最近一次拦截/拒绝密友来电的时间

void WACallNoteHiddenCallActive(void) {
    gWACallLastHiddenCall = CFAbsoluteTimeGetCurrent();
}

BOOL WACallRecentlyHandledHiddenCall(void) {
    CFAbsoluteTime t = gWACallLastHiddenCall;
    return t > 0 && (CFAbsoluteTimeGetCurrent() - t) <= 45.0;
}

#pragma mark - 通用取值

static id WACallKV(id obj, NSString *key) {
    if (!obj || !key.length || obj == [NSNull null]) return nil;
    if ([obj isKindOfClass:[NSString class]] || [obj isKindOfClass:[NSNumber class]]) return nil;
    @try { return [obj valueForKey:key]; } @catch (NSException *e) { return nil; }
}

static id WACallProp(id obj, NSString *key) {
    if (!obj || !key.length) return nil;
    @try { return [obj valueForKey:key]; } @catch (NSException *e) { return nil; }
}

static NSString *WACallStringVal(id v) {
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v stringValue];
    return nil;
}

static uint64_t WACallUInt64Val(id v) {
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v unsignedLongLongValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)v;
        if (!s.length) return 0;
        return strtoull(s.UTF8String, NULL, 0);
    }
    if ([v respondsToSelector:@selector(unsignedLongLongValue)]) {
        @try { return ((uint64_t (*)(id, SEL))objc_msgSend)(v, @selector(unsignedLongLongValue)); } @catch (NSException *e) {}
    }
    return 0;
}

static BOOL WACallBoolVal(id v) {
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v boolValue];
    return NO;
}

static BOOL WACallLooksLikeSid(NSString *s) {
    if (!s.length || s.length < 3 || s.length > 160) return NO;
    if ([s rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return NO;
    if ([s containsString:@"邀请"] || [s containsString:@"通话"] || [s containsString:@"微信"]) return NO;
    return YES;
}

static void WACallAddSid(NSMutableArray *arr, id v) {
    NSString *s = WACallStringVal(v);
    if (WACallLooksLikeSid(s) && ![arr containsObject:s]) [arr addObject:s];
}

// 收集对象里所有可能的会话 id（联系人/群/发起人），优先选隐藏集合中的那个
static NSString *WACallResolveSid(id obj, NSString *hintSid) {
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    if (hintSid.length) WACallAddSid(cands, hintSid);
    if (obj) {
        if ([obj isKindOfClass:[NSString class]]) WACallAddSid(cands, obj);
        NSString *v = [WAFriendVault sessionIdFromObject:obj];
        if (WACallLooksLikeSid(v)) WACallAddSid(cands, v);
        id contact = WACallKV(obj, @"contact");
        if (contact) WACallAddSid(cands, [WAFriendVault sessionIdFromObject:contact]);
        id mono = WACallKV(obj, @"monoMsg") ?: WACallKV(obj, @"m_monoMsg");
        NSArray *keys = @[@"m_fromUser", @"fromUser", @"fromUserName", @"m_nsFromUsr", @"m_nsUserName",
                          @"userName", @"username", @"m_userName", @"m_inviteUser", @"m_sender",
                          @"m_group", @"m_groupId", @"groupId", @"m_nsChatName", @"m_nsToUsr"];
        for (NSString *k in keys) {
            WACallAddSid(cands, WACallKV(obj, k));
            if (mono) WACallAddSid(cands, WACallKV(mono, k));
        }
        if (contact) {
            for (NSString *k in @[@"m_nsUsrName", @"m_nsUserName", @"userName", @"username"]) {
                WACallAddSid(cands, WACallKV(contact, k));
            }
        }
    }
    if (!cands.count) return nil;
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    if (hidden.count) {
        for (NSString *s in cands) {
            if ([hidden containsObject:s]) return s;
        }
    }
    return cands[0];
}

static uint64_t WACallResolveNum(id obj, NSArray<NSString *> *keys) {
    if (!obj) return 0;
    id mono = WACallKV(obj, @"monoMsg") ?: WACallKV(obj, @"m_monoMsg");
    for (NSString *k in keys) {
        uint64_t n = WACallUInt64Val(WACallKV(obj, k));
        if (n) return n;
    }
    if (mono) {
        for (NSString *k in keys) {
            uint64_t n = WACallUInt64Val(WACallKV(mono, k));
            if (n) return n;
        }
    }
    return 0;
}

static BOOL WACallVideoFlag(id obj) {
    if (!obj) return NO;
    id v = WACallKV(obj, @"isVideo");
    if (v && ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])) return WACallBoolVal(v);
    v = WACallKV(obj, @"m_isVideo");
    if (v && ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])) return WACallBoolVal(v);
    // VoipMonoMsg: isVideo = (m_mode == 0)
    v = WACallKV(obj, @"m_mode");
    if (v && ([v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSString class]])) return [v intValue] == 0;
    return NO;
}

// CMessageWrap 是否通话类消息（type=50 为 VoIP 通话信令/未接记录）
static BOOL WACallWrapIsVoip(id wrap) {
    if (!wrap) return NO;
    @try {
        id t = [wrap valueForKey:@"m_uiMessageType"];
        if ([t respondsToSelector:@selector(unsignedIntValue)]) {
            if ([t unsignedIntValue] == 50) return YES;
        }
    } @catch (NSException *e) {}
    return NO;
}

static void WACallExtract(id obj, NSString *hintSid, uint64_t hintRid, uint64_t hintRkey,
                          NSString **outSid, uint64_t *outRid, uint64_t *outRkey,
                          BOOL *outVideo, BOOL *outIlink) {
    NSString *sid = WACallResolveSid(obj, hintSid);
    uint64_t rid = hintRid;
    if (!rid) rid = WACallResolveNum(obj, @[@"roomID", @"roomId", @"m_roomId", @"m_iRoomId", @"m_iVoipRoomid", @"roomid"]);
    uint64_t rkey = hintRkey;
    if (!rkey) rkey = WACallResolveNum(obj, @[@"roomKey", @"m_roomKey", @"m_nRoomKey", @"m_lRoomKey", @"roomkey"]);
    BOOL video = WACallVideoFlag(obj);
    id mono = WACallKV(obj, @"monoMsg") ?: WACallKV(obj, @"m_monoMsg");
    if (!video && mono) video = WACallVideoFlag(mono);
    BOOL ilink = NO;
    id iv = WACallKV(obj, @"isFromIlink") ?: WACallKV(obj, @"isilink") ?: WACallKV(obj, @"m_isIlink");
    if (iv && ([iv isKindOfClass:[NSNumber class]] || [iv isKindOfClass:[NSString class]])) ilink = WACallBoolVal(iv);
    if (!ilink && mono) {
        iv = WACallKV(mono, @"isFromIlink") ?: WACallKV(mono, @"isilink");
        if (iv && ([iv isKindOfClass:[NSNumber class]] || [iv isKindOfClass:[NSString class]])) ilink = WACallBoolVal(iv);
    }
    if (outSid) *outSid = sid;
    if (outRid) *outRid = rid;
    if (outRkey) *outRkey = rkey;
    if (outVideo) *outVideo = video;
    if (outIlink) *outIlink = ilink;
}

#pragma mark - 基础服务/状态

static id WACallFindService(NSString *className) {
    Class cls = objc_getClass(className.UTF8String);
    if (!cls) return nil;
    Class centerCls = objc_getClass("MMServiceCenter");
    if (centerCls) {
        @try {
            id center = ((id (*)(id, SEL))objc_msgSend)(centerCls, sel_registerName("defaultCenter"));
            id svc = ((id (*)(id, SEL, id))objc_msgSend)(center, sel_registerName("getService:"), cls);
            if (svc) return svc;
        } @catch (NSException *e) {}
    }
    @try {
        if ([cls respondsToSelector:sel_registerName("sharedInstance")]) {
            return ((id (*)(id, SEL))objc_msgSend)(cls, sel_registerName("sharedInstance"));
        }
    } @catch (NSException *e) {}
    return nil;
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

static id WACallContactForSession(NSString *sid) {
    if (!sid.length) return nil;
    id mgr = WACallFindService(@"CContactMgr");
    if (!mgr) return nil;
    SEL s = sel_registerName("getContactByName:");
    if (![mgr respondsToSelector:s]) return nil;
    @try {
        id c = ((id (*)(id, SEL, id))objc_msgSend)(mgr, s, sid);
        if (!c || [c isKindOfClass:[NSString class]] || [c isKindOfClass:[NSNumber class]]) return nil;
        return c;
    } @catch (NSException *e) { return nil; }
}

static BOOL WACallIsHiddenSid(NSString *sid) {
    if (!sid.length) return NO;
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    return hidden.count && [hidden containsObject:sid];
}

static BOOL WACallMarkHandled(NSString *key) {
    if (!key.length) return YES;
    if (!gWACallHandled) gWACallHandled = [NSMutableDictionary dictionary];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    @synchronized (gWACallHandled) {
        for (NSString *k in [gWACallHandled allKeys]) {
            if (now - [gWACallHandled[k] doubleValue] > 5.0) [gWACallHandled removeObjectForKey:k];
        }
        NSNumber *last = gWACallHandled[key];
        // 同一通来电多路钩子会在 1 秒内重复触发；5 秒后再次收到同一 roomID 视为新来电（重拨）
        if (last && now - last.doubleValue < 5.0) return NO;
        gWACallHandled[key] = @(now);
        return YES;
    }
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

static BOOL WACallPendingAlive(NSString *key, long long token) {
    if (!key.length || !gWACallPending) return NO;
    @synchronized (gWACallPending) {
        NSNumber *cur = gWACallPending[key];
        return cur && cur.longLongValue == token;
    }
}

#pragma mark - 已投递通知巡检/清理（含 APNs 远程推送横幅）

static BOOL WACallTextLikeCall(NSString *text) {
    if (!text.length) return NO;
    NSString *lower = text.lowercaseString;
    NSArray<NSString *> *kws = @[@"通话", @"来电", @"未接", @"邀请", @"视频", @"语音", @"电话", @"voip", @"call", @"video", @"invite"];
    for (NSString *kw in kws) {
        if ([text rangeOfString:kw].location != NSNotFound ||
            [lower rangeOfString:kw].location != NSNotFound) return YES;
    }
    return NO;
}

// 巡检系统已投递通知（含 APNs 远程 alert 推送与本地通知），记录来源 trigger 并移除通话类通知
static void WACallInspectDeliveredNotifications(NSString *sid, NSString *stage) {
    Class cc = NSClassFromString(@"UNUserNotificationCenter");
    if (!cc) return;
    SEL curSel = NSSelectorFromString(@"currentNotificationCenter");
    if (![cc respondsToSelector:curSel]) return;
    id center = nil;
    @try { center = ((id (*)(id, SEL))objc_msgSend)((id)cc, curSel); } @catch (NSException *e) { center = nil; }
    if (!center) return;
    SEL getSel = NSSelectorFromString(@"getDeliveredNotificationsWithCompletionHandler:");
    SEL remSel = NSSelectorFromString(@"removeDeliveredNotificationsWithIdentifiers:");
    if (![center respondsToSelector:getSel]) return;
    NSString *name = sid.length ? [WAFriendVault displayNameForSession:sid] : nil;
    void (^handler)(id) = ^(id notifs) {
        @try {
            NSArray *arr = [notifs isKindOfClass:[NSArray class]] ? (NSArray *)notifs : @[];
            NSMutableArray *toRemove = [NSMutableArray array];
            WADiagLog(@"密友·已投递通知巡检[%@]: 共 %lu 条", stage, (unsigned long)arr.count);
            for (id n in arr) {
                id req = WACallKV(n, @"request");
                id content = WACallKV(req, @"content");
                id ident = WACallKV(req, @"identifier");
                id trigger = WACallKV(req, @"trigger");
                NSString *title = WACallStringVal(WACallKV(content, @"title"));
                NSString *subtitle = WACallStringVal(WACallKV(content, @"subtitle"));
                NSString *body = WACallStringVal(WACallKV(content, @"body"));
                NSString *text = [NSString stringWithFormat:@"%@ %@ %@", title ?: @"", subtitle ?: @"", body ?: @""];
                BOOL hit = WACallTextLikeCall(text);
                if (!hit && sid.length && [text rangeOfString:sid].location != NSNotFound) hit = YES;
                if (!hit && name.length >= 2 && [text rangeOfString:name].location != NSNotFound) hit = YES;
                NSString *identStr = WACallStringVal(ident);
                WADiagLog(@"密友·已投递通知[%@]: ident=%@ title=%@ subtitle=%@ body=%@ trigger=%@ 命中=%@",
                          stage, identStr ?: @"", title ?: @"", subtitle ?: @"", body ?: @"",
                          trigger ? NSStringFromClass([trigger class]) : @"nil", hit ? @"是" : @"否");
                if (hit && identStr.length) [toRemove addObject:identStr];
            }
            if (toRemove.count && [center respondsToSelector:remSel]) {
                ((void (*)(id, SEL, id))objc_msgSend)(center, remSel, toRemove);
                WADiagLog(@"密友·已移除通话类已投递通知 %lu 条[%@]", (unsigned long)toRemove.count, stage);
            }
        } @catch (NSException *e) {
            WADiagLog(@"密友·已投递通知巡检异常: %@", e.reason);
        }
    };
    ((void (*)(id, SEL, id))objc_msgSend)(center, getSel, handler);
}

static void WACallScheduleNotificationCleanup(NSString *sid) {
    if (!sid.length) return;
    if (!WAConfig.shared.vaultEnabled || !WAConfig.shared.vaultCallHangupEnabled) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try { WACallInspectDeliveredNotifications(sid, @"0.4s"); } @catch (NSException *e) {}
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            if (WACallRecentlyHandledHiddenCall()) WACallInspectDeliveredNotifications(sid, @"2.0s");
        } @catch (NSException *e) {}
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            if (WACallRecentlyHandledHiddenCall()) WACallInspectDeliveredNotifications(sid, @"6.0s");
        } @catch (NSException *e) {}
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            if (WACallRecentlyHandledHiddenCall()) WACallInspectDeliveredNotifications(sid, @"15.0s");
        } @catch (NSException *e) {}
    });
}

#pragma mark - 自动回复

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
    if (!cfg.vaultCallAutoReplyEnabled || !sid.length) return;
    NSString *text = [cfg.vaultCallReplyText stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length) {
        WADiagLog(@"密友·挂断自动回复跳过(回复内容为空)");
        return;
    }
    // 同一通来电被多路钩子重复触发时只发一条回复（15 秒内的重复安排忽略；对方重拨间隔通常更久）
    if (!gWACallReplied) gWACallReplied = [NSMutableDictionary dictionary];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    @synchronized (gWACallReplied) {
        NSNumber *last = gWACallReplied[sid];
        if (last && now - last.doubleValue < 15.0) {
            WADiagLog(@"密友·挂断自动回复跳过(15 秒内已安排过): %@", sid);
            return;
        }
        gWACallReplied[sid] = @(now);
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

#pragma mark - 拒绝来电（不展示来电界面/通知）

static BOOL WACallRejectDirect(NSString *sid, uint64_t rid, uint64_t rkey, id info, BOOL isIlink, BOOL isVideo) {
    id contact = WACallContactForSession(sid);
    if (!contact && info) {
        id c = WACallKV(info, @"contact");
        if (c && ![c isKindOfClass:[NSString class]]) {
            SEL nsSel = sel_registerName("m_nsUsrName");
            if ([c respondsToSelector:nsSel]) contact = c;
        }
    }
    BOOL ok = NO;
    NSString *via = @"";
    if (contact && [contact respondsToSelector:sel_registerName("m_nsUsrName")] && (rid || rkey)) {
        SEL uiSel = sel_registerName("Reject:withRoomId:andKey:isilink:");
        id uiMgr = WACallFindService(@"VoipUIManager");
        if (uiMgr && [uiMgr respondsToSelector:uiSel]) {
            @try {
                ((void (*)(id, SEL, id, uint64_t, uint64_t, BOOL))objc_msgSend)(uiMgr, uiSel, contact, rid, rkey, isIlink);
                ok = YES; via = @"VoipUIManager";
            } @catch (NSException *e) {
                WADiagLog(@"密友·VoipUIManager 拒绝异常: %@", e.reason);
            }
        }
        if (!ok) {
            SEL vSel = sel_registerName("Reject:withRoomId:andKey:");
            id voipMgr = WACallFindService(@"VOIPMgr");
            if (voipMgr && [voipMgr respondsToSelector:vSel]) {
                @try {
                    ((void (*)(id, SEL, id, uint64_t, uint64_t))objc_msgSend)(voipMgr, vSel, contact, rid, rkey);
                    ok = YES; via = @"VOIPMgr";
                } @catch (NSException *e) {
                    WADiagLog(@"密友·VOIPMgr 拒绝异常: %@", e.reason);
                }
            }
        }
    }
    if (!ok && info) {
        id svc = WACallDefaultService();
        SEL rejSel = sel_registerName("rejectInvitationWithInfo:");
        if (svc && [svc respondsToSelector:rejSel]) {
            @try {
                ((void (*)(id, SEL, id))objc_msgSend)(svc, rejSel, info);
                ok = YES; via = @"rejectInvitationWithInfo";
            } @catch (NSException *e) {
                WADiagLog(@"密友·rejectInvitationWithInfo 异常: %@", e.reason);
            }
        }
    }
    if (ok) {
        WADiagLog(@"密友·已静默拒绝来电: 来自=%@ 类型=%@ roomID=%llu 方式=%@",
                  sid ?: @"未知", isVideo ? @"视频" : @"语音", rid, via);
    } else {
        WADiagLog(@"密友·静默拒绝失败: 来自=%@ roomID=%llu key=%llu (联系人=%@)",
                  sid ?: @"未知", rid, rkey, contact ? @"有" : @"无");
    }
    return ok;
}

// 拒绝来电后安排挂断回复；直连拒绝失败时再尝试关闭来电界面（视频/语音通用兜底）
static void WACallRejectThenReply(NSString *sid, uint64_t rid, uint64_t rkey, id info,
                                  BOOL isIlink, BOOL isVideo, id monoMsg, NSString *source) {
    if (WACallRejectDirect(sid, rid, rkey, info, isIlink, isVideo)) {
        WACallScheduleNotificationCleanup(sid);
        WACallScheduleReply(sid);
        return;
    }
    id uiMgr = WACallFindService(@"VoipUIManager");
    SEL cancelSel = sel_registerName("closeByCancellationWithMonoMsg:");
    if (uiMgr && monoMsg && [uiMgr respondsToSelector:cancelSel]) {
        @try {
            ((void (*)(id, SEL, id))objc_msgSend)(uiMgr, cancelSel, monoMsg);
            WADiagLog(@"密友·已关闭来电界面(%@): 来自=%@ 类型=%@ roomID=%llu",
                      source, sid ?: @"未知", isVideo ? @"视频" : @"语音", rid);
            WACallScheduleReply(sid);
            return;
        } @catch (NSException *e) {
            WADiagLog(@"密友·closeByCancellationWithMonoMsg 异常: %@", e.reason);
        }
    }
    WADiagLog(@"密友·静默拒绝未成功(%@)，未安排自动回复: 来自=%@ roomID=%llu key=%llu",
              source, sid ?: @"未知", rid, rkey);
}

// 进入/开始展示来电界面后兜底（没有 roomID/roomKey 时退回旧的界面 hangup 路径）
static void WACallFireAutoHangup(id savedInfo, NSString *sid, unsigned long long rid, BOOL isVideo) {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultCallHangupEnabled) {
        WADiagLog(@"密友·自动挂断取消(已关闭自动挂断)");
        return;
    }
    if (!WACallIsHiddenSid(sid)) {
        WADiagLog(@"密友·自动挂断取消(当前非隐藏态或已移出密友): %@", sid);
        return;
    }
    id svc = WACallDefaultService();
    if (!svc) {
        WADiagLog(@"密友·自动挂断失败: VoIPInvitationService 不可用");
        return;
    }
    id vc = WACallProp(svc, @"viewController");
    id curInfo = vc ? WACallProp(vc, @"info") : nil;
    uint64_t curRid = WACallUInt64Val(WACallProp(curInfo, @"roomID"));
    if (curInfo && rid && curRid && curRid != rid) {
        WADiagLog(@"密友·自动挂断跳过(来电已变更 roomID=%llu)", curRid);
        return;
    }
    id accepted = WACallProp(svc, @"acceptedInvitationInfo");
    if (accepted) {
        WADiagLog(@"密友·自动挂断跳过(来电已接通)");
        return;
    }
    SEL hangSel = sel_registerName("hangup");
    if (vc && [vc respondsToSelector:hangSel]) {
        ((void (*)(id, SEL))objc_msgSend)(vc, hangSel);
        WADiagLog(@"密友·已自动挂断来电: 来自=%@ 类型=%@ roomID=%llu", sid, isVideo ? @"视频" : @"语音", rid);
        WACallScheduleReply(sid);
        return;
    }
    id target = curInfo ?: savedInfo;
    if (target) {
        uint64_t drid = rid ?: WACallUInt64Val(WACallProp(target, @"roomID"));
        uint64_t drkey = WACallUInt64Val(WACallProp(target, @"roomKey"));
        BOOL ilink = NO;
        id iv = WACallProp(target, @"isFromIlink");
        if (iv) ilink = WACallBoolVal(iv);
        if (WACallRejectDirect(sid, drid, drkey, target, ilink, isVideo)) {
            WACallScheduleReply(sid);
            return;
        }
    }
    WADiagLog(@"密友·自动挂断失败: 未找到可用的挂断/拒绝入口");
}

static void WACallEvaluateInvitation(id service, id info, uint64_t argRoomID) {
    @try {
        WAConfig *cfg = WAConfig.shared;
        NSString *sid = WACallResolveSid(info, nil);
        BOOL isVideo = WACallVideoFlag(info);
        unsigned long long rid = WACallUInt64Val(WACallProp(info, @"roomID"));
        if (!rid) rid = argRoomID;
        BOOL isHidden = WACallIsHiddenSid(sid);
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @try {
                if (!WACallPendingAlive(key, token)) return;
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

// 命中密友来电后的实际处理：立即同步发送拒绝信令（不让对方多等），失败才按设置延时重试
static void WACallHandleHiddenIncoming(NSString *sid, uint64_t rid, uint64_t rkey, id info, id monoMsg,
                                       BOOL isVideo, BOOL isIlink, NSString *source) {
    WAConfig *cfg = WAConfig.shared;
    WACallNoteHiddenCallActive();
    NSString *key = rid ? [NSString stringWithFormat:@"%llu", rid] : (sid.length ? sid : @"incoming");
    if (!WACallMarkHandled(key)) {
        WADiagLog(@"密友·同一来电重复触发(%@)，已忽略", source);
        return;
    }
    WADiagLog(@"密友·来电命中密友: %@ (%@) 立即静默拒绝 类型=%@ roomID=%llu",
              sid ?: @"未知", source, isVideo ? @"视频" : @"语音", rid);
    if (WACallRejectDirect(sid, rid, rkey, info, isIlink, isVideo)) {
        WACallPendingRemove(key);
        WACallScheduleReply(sid);
        WACallScheduleNotificationCleanup(sid);
        return;
    }
    // 立即拒绝未成功（例如房间尚未就绪）：按设置延时再重试一次，仍失败则走界面挂断兜底
    NSInteger delaySec = cfg.vaultCallHangupDelay;
    if (delaySec < 0) delaySec = 0;
    if (delaySec > 30) delaySec = 30;
    if (!gWACallPending) gWACallPending = [NSMutableDictionary dictionary];
    long long token = ++gWACallTokenSeq;
    @synchronized (gWACallPending) {
        gWACallPending[key] = @(token);
    }
    WADiagLog(@"密友·立即拒绝未成功，将于 %ld 秒后重试: %@ (%@)", (long)delaySec, sid ?: @"未知", source);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            if (!WACallPendingAlive(key, token)) return;
            WACallPendingRemove(key);
            if (!WAConfig.shared.vaultCallHangupEnabled) return;
            if (!WACallIsHiddenSid(sid)) return;
            WACallRejectThenReply(sid, rid, rkey, info, isIlink, isVideo, monoMsg, source);
        } @catch (NSException *e) {
            WADiagLog(@"密友·静默拒绝异常: %@", e.reason);
        }
    });
}

// 隐藏密友来电的统一前置处理：命中返回 YES 表示已接管（不再调用宿主原实现，界面/通知都不会出现）
static BOOL WACallPrehandle(NSString *sid, uint64_t rid, uint64_t rkey, id info, id monoMsg,
                            BOOL isVideo, BOOL isIlink, NSString *source) {
    WAConfig *cfg = WAConfig.shared;
    BOOL hidden = WACallIsHiddenSid(sid);
    WADiagLog(@"密友·通话入口[%@]: 来自=%@ 类型=%@ 密友=%@ 自动挂断=%@ roomID=%llu key=%llu",
              source, sid.length ? sid : @"未知", isVideo ? @"视频" : @"语音",
              hidden ? @"是" : @"否", cfg.vaultCallHangupEnabled ? @"开" : @"关", rid, rkey);
    if (!hidden) return NO;
    if (!cfg.vaultCallHangupEnabled) return NO;
    if (!rid && !rkey) {
        WADiagLog(@"密友·来电缺少 roomID/roomKey，改由宿主展示后挂断");
        return NO;
    }
    WACallHandleHiddenIncoming(sid, rid, rkey, info, monoMsg, isVideo, isIlink, source);
    return YES;
}

#pragma mark - VoIPInvitationService hooks

static BOOL WACallHandleInviteIMP(id self, SEL _cmd, id info, uint64_t roomID, uint64_t roomKey) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(info, nil, roomID, roomKey, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, info, WACallKV(info, @"monoMsg"), video, ilink, @"handleInvitationInfo")) {
        return YES;
    }
    BOOL ret = NO;
    if (gWACallOrigHandleInvite) {
        ret = ((WAHandleInviteIMP)gWACallOrigHandleInvite)(self, _cmd, info, roomID, roomKey);
    }
    if (ret) WACallEvaluateInvitation(self, info, roomID);
    return ret;
}

static BOOL WACallHandleInviteMonoIMP(id self, SEL _cmd, id monoMsg, uint64_t roomID, uint64_t roomKey) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(monoMsg, nil, roomID, roomKey, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, nil, monoMsg, video, ilink, @"handleInviteMonoMsg")) {
        return YES;
    }
    BOOL ret = NO;
    if (gWACallOrigHandleInviteMono) {
        ret = ((BOOL (*)(id, SEL, id, uint64_t, uint64_t))gWACallOrigHandleInviteMono)(self, _cmd, monoMsg, roomID, roomKey);
    }
    if (ret && WACallIsHiddenSid(sid) && WAConfig.shared.vaultCallHangupEnabled) {
        id svc = self;
        id cur = nil;
        SEL curSel = sel_registerName("currentViewInfo");
        if ([svc respondsToSelector:curSel]) cur = ((id (*)(id, SEL))objc_msgSend)(svc, curSel);
        if (!cur) {
            id vc = WACallProp(svc, @"viewController");
            if (vc) cur = WACallProp(vc, @"info");
        }
        if (cur) WACallEvaluateInvitation(svc, cur, roomID);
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

// -handleCancelMonoMsgWithRoomID:roomKey:fromUserName: 返回 BOOL（B40@0:8Q16q24@32）
static BOOL WACallCancelIMP(id self, SEL _cmd, uint64_t roomID, uint64_t roomKey, id fromUser) {
    WACallPendingClearAll();
    if (gWACallOrigCancel) {
        return ((BOOL (*)(id, SEL, uint64_t, uint64_t, id))gWACallOrigCancel)(self, _cmd, roomID, roomKey, fromUser);
    }
    return NO;
}

#pragma mark - VOIPMessageMgr hooks

// +[VOIPMessageMgr handleInviteMonoMsg:] (BOOL, 参数 VoipMonoMsg)
static BOOL WACallMsgMgrHandleInviteIMP(id self, SEL _cmd, id monoMsg) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(monoMsg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, nil, monoMsg, video, ilink, @"VOIPMessageMgr.handleInviteMonoMsg")) {
        return YES;
    }
    if (gWACallOrigMsgHandleInvite) {
        return ((BOOL (*)(id, SEL, id))gWACallOrigMsgHandleInvite)(self, _cmd, monoMsg);
    }
    return NO;
}

static BOOL WACallMsgMgrStartViewIMP(id self, SEL _cmd, id monoMsg) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(monoMsg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, nil, monoMsg, video, ilink, @"VOIPMessageMgr.startVoipView")) return YES;
    if (gWACallOrigMsgStartView) return ((BOOL (*)(id, SEL, id))gWACallOrigMsgStartView)(self, _cmd, monoMsg);
    return NO;
}

static BOOL WACallMsgMgrOnHandleIMP(id self, SEL _cmd, id msg) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, nil, msg, video, ilink, @"VOIPMessageMgr.onMonoServiceMsgHandle")) return YES;
    if (gWACallOrigMsgOnHandle) return ((BOOL (*)(id, SEL, id))gWACallOrigMsgOnHandle)(self, _cmd, msg);
    return NO;
}

static void WACallMsgMgrOnStartIMP(id self, SEL _cmd, id msg) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, nil, msg, video, ilink, @"VOIPMessageMgr.onMonoServiceMsgStart")) return;
    if (gWACallOrigMsgOnStart) ((void (*)(id, SEL, id))gWACallOrigMsgOnStart)(self, _cmd, msg);
}

#pragma mark - MonoServiceMsgMgr hooks（VoipMonoMsg / type=50 视频与语音来电信令入口）

// -[MonoServiceMsgMgr processInviteMsg:] (void, 参数 VoipMonoMsg)
static void WACallMonoInviteIMP(id self, SEL _cmd, id msg) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallPrehandle(sid, rid, rkey, nil, msg, video, ilink, @"MonoServiceMsgMgr.processInviteMsg")) return;
    if (gWACallOrigMonoInvite) ((void (*)(id, SEL, id))gWACallOrigMonoInvite)(self, _cmd, msg);
}

// -[MonoServiceMsgMgr showLocalNotificationWithMsg:repeatVibration:silently:] / 2 参版本
static void WACallMonoLocalNotifSilentIMP(id self, SEL _cmd, id msg, BOOL repeat, BOOL silently) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallIsHiddenSid(sid) && WAConfig.shared.vaultEnabled) {
        WADiagLog(@"密友·已拦截VoIP本地通知(MonoServiceMsgMgr.silent): 来自=%@ 类型=%@ roomID=%llu",
                  sid, video ? @"视频" : @"语音", rid);
        return;
    }
    if (gWACallOrigMonoLocalNotifSilent) {
        ((void (*)(id, SEL, id, BOOL, BOOL))gWACallOrigMonoLocalNotifSilent)(self, _cmd, msg, repeat, silently);
    }
}

static void WACallMonoLocalNotifIMP(id self, SEL _cmd, id msg, BOOL repeat) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
    if (WACallIsHiddenSid(sid) && WAConfig.shared.vaultEnabled) {
        WADiagLog(@"密友·已拦截VoIP本地通知(MonoServiceMsgMgr): 来自=%@ 类型=%@ roomID=%llu",
                  sid, video ? @"视频" : @"语音", rid);
        return;
    }
    if (gWACallOrigMonoLocalNotif) {
        ((void (*)(id, SEL, id, BOOL))gWACallOrigMonoLocalNotif)(self, _cmd, msg, repeat);
    }
}

#pragma mark - VoipUIManager 来电窗口兜底（语音/视频最终展示入口）

// -[VoipUIManager openAudioWindowWithContext:] / -openVideoWindowWithContext: / -openWindowWithContext:
// context 含 contact/msgWrap/monoMsg/isCaller/from/startInApp/completion
// 返回 YES 表示已接管（密友来电被立即静默拒绝，不调用宿主原实现，来电窗口不显示）
static BOOL WACallHandleOpenWindow(id self, SEL _cmd, id ctx) {
    @try {
        const char *selName = sel_getName(_cmd);
        BOOL videoBySel = (selName && strstr(selName, "Video") != NULL);
        BOOL genericWindow = (selName && strstr(selName, "openWindowWithContext") != NULL);
        id mono = WACallKV(ctx, @"monoMsg");
        id wrap = WACallKV(ctx, @"msgWrap");
        id contact = WACallKV(ctx, @"contact");
        id isCallerV = WACallKV(ctx, @"isCaller");
        BOOL isCaller = WACallBoolVal(isCallerV);
        NSString *sid = WACallResolveSid(ctx, nil);
        if (!sid.length && mono) sid = WACallResolveSid(mono, nil);
        if (!sid.length && wrap) sid = WACallResolveSid(wrap, nil);
        if (!sid.length && contact) {
            for (NSString *k in @[@"m_nsUsrName", @"m_nsUserName", @"userName", @"username"]) {
                NSString *cand = WACallStringVal(WACallKV(contact, k));
                if (WACallLooksLikeSid(cand)) { sid = cand; break; }
            }
        }
        uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
        id src = mono ?: wrap ?: ctx;
        WACallExtract(src, sid, 0, 0, &sid, &rid, &rkey, &video, &ilink);
        if (!video) {
            if (WACallVideoFlag(ctx)) video = YES;
            else if (WACallVideoFlag(src)) video = YES;
            else if (videoBySel) video = YES;
        }
        BOOL hidden = WACallIsHiddenSid(sid);
        WAConfig *cfg = WAConfig.shared;
        NSString *winName = genericWindow ? @"openWindow" : (videoBySel ? @"openVideoWindow" : @"openAudioWindow");
        WADiagLog(@"密友·来电窗口[%@]: 来自=%@ 类型=%@ 密友=%@ caller=%@(%@) 自动挂断=%@ roomID=%llu key=%llu",
                  winName, sid.length ? sid : @"未知", video ? @"视频" : @"语音",
                  hidden ? @"是" : @"否", isCaller ? @"是" : @"否",
                  isCallerV ? NSStringFromClass([isCallerV class]) : @"nil",
                  cfg.vaultCallHangupEnabled ? @"开" : @"关", rid, rkey);
        // 只处理呼入：isCaller 明确为真才是本人呼出；isCaller 缺失时带 monoMsg/msgWrap 也视为呼入
        BOOL incoming = (isCallerV != nil) ? !isCaller : (mono != nil || wrap != nil);
        if (incoming && hidden && cfg.vaultCallHangupEnabled) {
            WADiagLog(@"密友·来电窗口命中密友: %@ (%@) 立即静默拒绝 类型=%@ roomID=%llu",
                      sid ?: @"未知", winName, video ? @"视频" : @"语音", rid);
            WACallHandleHiddenIncoming(sid, rid, rkey, ctx, mono ?: wrap, video, ilink, winName);
            return YES; // 不调用原实现，来电窗口不显示
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·来电窗口处理异常: %@", e.reason);
    }
    return NO;
}

static void WACallOpenWindowIMP(id self, SEL _cmd, id ctx) {
    if (WACallHandleOpenWindow(self, _cmd, ctx)) return;
    const char *selName = sel_getName(_cmd);
    IMP orig = NULL;
    if (selName && strstr(selName, "openWindowWithContext")) orig = gWACallOrigOpenWindow;
    else if (selName && strstr(selName, "Video")) orig = gWACallOrigOpenVideo;
    else orig = gWACallOrigOpenAudio;
    if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, ctx);
}

// -[VoipUIManager openWindowWithContext:] 返回 BOOL（enc=B24@0:8@16），必须按 BOOL 签名转发
static BOOL WACallOpenWindowBoolIMP(id self, SEL _cmd, id ctx) {
    if (WACallHandleOpenWindow(self, _cmd, ctx)) return NO;
    if (gWACallOrigOpenWindow) {
        return ((BOOL (*)(id, SEL, id))gWACallOrigOpenWindow)(self, _cmd, ctx);
    }
    return NO;
}

// 观测定位于 CallKit 来电界面/通话卡片（只记日志并转发，不改变行为）
static IMP gWACallOrigCheckCallerView = NULL;
static IMP gWACallOrigOpenCallerView = NULL;
static IMP gWACallOrigDisplayViopCard = NULL;

static void WACallCheckCallerViewIMP(id self, SEL _cmd) {
    WADiagLog(@"密友·通话界面方法[checkAndOpenVoipCallerViewByCallKit]");
    if (gWACallOrigCheckCallerView) ((void (*)(id, SEL))gWACallOrigCheckCallerView)(self, _cmd);
}

static void WACallOpenCallerViewIMP(id self, SEL _cmd, id contact) {
    NSString *sid = nil;
    if (contact) {
        if (WACallLooksLikeSid(WACallStringVal(contact))) sid = WACallStringVal(contact);
        else sid = WACallResolveSid(contact, nil);
    }
    WADiagLog(@"密友·通话界面方法[openVoipCallerViewByCallKitWithContact]: 来自=%@ 密友=%@",
              sid.length ? sid : @"未知", WACallIsHiddenSid(sid) ? @"是" : @"否");
    if (gWACallOrigOpenCallerView) ((void (*)(id, SEL, id))gWACallOrigOpenCallerView)(self, _cmd, contact);
}

static void WACallDisplayViopCardIMP(id self, SEL _cmd) {
    WADiagLog(@"密友·通话界面方法[displayViopCard]");
    if (gWACallOrigDisplayViopCard) ((void (*)(id, SEL))gWACallOrigDisplayViopCard)(self, _cmd);
}

#pragma mark - PushKit / CallKit / 本地推送 hooks

// -[VoIPPushKitNotifyService reportIncomingCallFromUser:ofType:withMsg:isPushKit:isMultitalk:]
static void WACallPushKitReportIMP(id self, SEL _cmd, id user, int ofType, id msg, BOOL isPushKit, BOOL isMultitalk) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, WACallStringVal(user), 0, 0, &sid, &rid, &rkey, &video, &ilink);
    WADiagLog(@"密友·来电参数[PushKit]: ofType=%d isPushKit=%d isMultitalk=%d msgClass=%@ isVideo=%@ m_mode=%@",
              ofType, isPushKit ? 1 : 0, isMultitalk ? 1 : 0, msg ? NSStringFromClass([msg class]) : @"nil",
              (id)WACallKV(msg, @"isVideo") ?: @"-", (id)WACallKV(msg, @"m_mode") ?: @"-");
    if (WACallPrehandle(sid, rid, rkey, msg, msg, video, ilink, @"PushKit.reportIncomingCall")) {
        WADiagLog(@"密友·已拦截通话推送通知(PushKit): %@", sid ?: @"未知");
        return;
    }
    if (gWACallOrigPushKitReport) {
        ((void (*)(id, SEL, id, int, id, BOOL, BOOL))gWACallOrigPushKitReport)(self, _cmd, user, ofType, msg, isPushKit, isMultitalk);
    }
}

// -[VoipCXMgr reportIncomingCallFromUser:ofType:withMsg:isPushKit:displayName:completion:]
static void WACallCXReportIMP(id self, SEL _cmd, id user, int ofType, id msg, BOOL isPushKit, id displayName, id completion) {
    NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
    WACallExtract(msg, WACallStringVal(user), 0, 0, &sid, &rid, &rkey, &video, &ilink);
    WADiagLog(@"密友·来电参数[CallKit]: ofType=%d isPushKit=%d displayName=%@ msgClass=%@ isVideo=%@ m_mode=%@",
              ofType, isPushKit ? 1 : 0, WACallStringVal(displayName) ?: @"-",
              msg ? NSStringFromClass([msg class]) : @"nil",
              (id)WACallKV(msg, @"isVideo") ?: @"-", (id)WACallKV(msg, @"m_mode") ?: @"-");
    if (WACallPrehandle(sid, rid, rkey, msg, msg, video, ilink, @"VoipCXMgr.reportIncomingCall")) {
        WADiagLog(@"密友·已拦截通话通知(CallKit): %@", sid ?: @"未知");
        return;
    }
    if (gWACallOrigCXReport) {
        ((void (*)(id, SEL, id, int, id, BOOL, id, id))gWACallOrigCXReport)(self, _cmd, user, ofType, msg, isPushKit, displayName, completion);
    }
}

static NSString *WACallProbeText(id obj);
static BOOL WACallShouldDropLocalNotifText(NSString *probe, NSString *ident, NSString *body, NSString *tag);

static BOOL WACallShouldDropLocalPush(id wrap, BOOL isFromVoipPush) {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultEnabled) return NO;
    NSString *sid = WACallResolveSid(wrap, nil);
    BOOL hidden = WACallIsHiddenSid(sid);
    BOOL voipWrap = WACallWrapIsVoip(wrap);
    BOOL callPush = isFromVoipPush || voipWrap || WACallRecentlyHandledHiddenCall();
    if (hidden && callPush) {
        if (cfg.vaultCallHangupEnabled || [WAConceal notifyModeForCurrentState] != WAVaultNotifyNative) return YES;
    }
    if ((isFromVoipPush || voipWrap) && sid.length == 0 && cfg.vaultCallHangupEnabled) return YES;
    return NO;
}

static void WACallLocalPush5IMP(id self, SEL _cmd, id wrap, id identifier, id fireDate, BOOL isFromVoipPush, BOOL shouldSilent) {
    BOOL handled = NO;
    @try {
        BOOL drop = WACallShouldDropLocalPush(wrap, isFromVoipPush);
        NSString *sid = WACallResolveSid(wrap, nil);
        BOOL forceLog = isFromVoipPush || WACallWrapIsVoip(wrap) || (WACallIsHiddenSid(sid) && WACallRecentlyHandledHiddenCall());
        if (!drop && (WACallRecentlyHandledHiddenCall() || WACallIsHiddenSid(sid))) {
            drop = WACallShouldDropLocalNotifText(WACallProbeText(wrap), WACallStringVal(identifier), nil, @"showPush5参");
        }
        if (drop) {
            WACallNoteHiddenCallActive();
            WADiagLog(@"密友·已拦截通话本地推送: 来自=%@ ident=%@ isFromVoipPush=%d",
                      sid.length ? sid : @"未知", identifier ?: @"", isFromVoipPush ? 1 : 0);
            handled = YES;
        } else if (forceLog) {
            WADiagLog(@"密友·通话本地推送放行: 来自=%@ ident=%@ isFromVoipPush=%d voipWrap=%d 策略=%@",
                      sid.length ? sid : @"未知", identifier ?: @"", isFromVoipPush ? 1 : 0,
                      WACallWrapIsVoip(wrap) ? 1 : 0, WAConfig.shared.vaultCallHangupEnabled ? @"开" : @"关");
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·通话本地推送处理异常: %@", e.reason);
    }
    if (!handled && gWACallOrigLocalPush5) {
        ((void (*)(id, SEL, id, id, id, BOOL, BOOL))gWACallOrigLocalPush5)(self, _cmd, wrap, identifier, fireDate, isFromVoipPush, shouldSilent);
    }
}

static void WACallLocalPush4IMP(id self, SEL _cmd, id wrap, id fireDate, BOOL isFromVoipPush) {
    BOOL handled = NO;
    @try {
        NSString *sid = WACallResolveSid(wrap, nil);
        BOOL hidden = WACallIsHiddenSid(sid);
        BOOL recent = WACallRecentlyHandledHiddenCall();
        BOOL voipWrap = WACallWrapIsVoip(wrap);
        BOOL drop = WACallShouldDropLocalPush(wrap, isFromVoipPush);
        NSString *probe = nil;
        if (!drop && (recent || hidden || isFromVoipPush || voipWrap)) {
            probe = WACallProbeText(wrap);
            drop = WACallShouldDropLocalNotifText(probe, nil, nil, @"showPush4参");
        }
        if (recent || hidden || isFromVoipPush || voipWrap) {
            unsigned int mtype = 0;
            @try { mtype = [[wrap valueForKey:@"m_uiMessageType"] unsignedIntValue]; } @catch (NSException *e) {}
            NSString *shortProbe = probe.length > 140 ? [[probe substringToIndex:140] stringByAppendingString:@"..."] : (probe ?: @"-");
            WADiagLog(@"密友·本地推送[4参]: 来自=%@ 密友=%@ isFromVoipPush=%d voipWrap=%d type=%u 拦截=%@ 内容=%@",
                      sid.length ? sid : @"未知", hidden ? @"是" : @"否", isFromVoipPush ? 1 : 0, voipWrap ? 1 : 0,
                      mtype, drop ? @"是" : @"否", shortProbe);
        }
        if (drop) {
            WACallNoteHiddenCallActive();
            WADiagLog(@"密友·已拦截通话本地推送(4参): 来自=%@ isFromVoipPush=%d",
                      sid.length ? sid : @"未知", isFromVoipPush ? 1 : 0);
            handled = YES;
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·通话本地推送处理异常(4参): %@", e.reason);
    }
    if (!handled && gWACallOrigLocalPush4) {
        ((void (*)(id, SEL, id, id, BOOL))gWACallOrigLocalPush4)(self, _cmd, wrap, fireDate, isFromVoipPush);
    }
}

// -[MMLocalNotificationMgr onReceiveVoIPPushInfo:]：VoIP 推送（视频/群通话）本地通知入口
static void WACallLocalNotifVoipPushIMP(id self, SEL _cmd, id pushInfo) {
    @try {
        NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
        WACallExtract(pushInfo, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
        BOOL hidden = WACallIsHiddenSid(sid);
        WADiagLog(@"密友·来电参数[VoIPPush通知]: 来自=%@ 类型=%@ 密友=%@ roomID=%llu class=%@",
                  sid.length ? sid : @"未知", video ? @"视频" : @"语音", hidden ? @"是" : @"否", rid,
                  pushInfo ? NSStringFromClass([pushInfo class]) : @"nil");
        if (hidden && WAConfig.shared.vaultEnabled && WAConfig.shared.vaultCallHangupEnabled) {
            WACallNoteHiddenCallActive();
            WADiagLog(@"密友·已拦截VoIP推送通知(MMLocalNotificationMgr): 来自=%@", sid);
            return;
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·VoIPPush 通知处理异常: %@", e.reason);
    }
    if (gWACallOrigLocalNotifVoipPushInfo) {
        ((void (*)(id, SEL, id))gWACallOrigLocalNotifVoipPushInfo)(self, _cmd, pushInfo);
    }
}

// -[VOIPMessageMgr onReceiveVoIPPushInfo:]：VoIP 推送消息入口
static void WACallMsgVoipPushIMP(id self, SEL _cmd, id pushInfo) {
    @try {
        NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
        WACallExtract(pushInfo, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
        BOOL hidden = WACallIsHiddenSid(sid);
        WADiagLog(@"密友·来电参数[VoIPPush消息]: 来自=%@ 类型=%@ 密友=%@ roomID=%llu class=%@",
                  sid.length ? sid : @"未知", video ? @"视频" : @"语音", hidden ? @"是" : @"否", rid,
                  pushInfo ? NSStringFromClass([pushInfo class]) : @"nil");
        if (hidden && WAConfig.shared.vaultEnabled && WAConfig.shared.vaultCallHangupEnabled) {
            WACallNoteHiddenCallActive();
            WADiagLog(@"密友·已拦截VoIP推送消息(VOIPMessageMgr): 来自=%@", sid);
            return;
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·VoIPPush 消息处理异常: %@", e.reason);
    }
    if (gWACallOrigMsgVoipPushInfo) {
        ((void (*)(id, SEL, id))gWACallOrigMsgVoipPushInfo)(self, _cmd, pushInfo);
    }
}

// -[VoIPPushService pushRegistry:didReceiveIncomingPushWithPayload:forType:withCompletionHandler:]：只记录诊断参数
static void WACallPushRegistryIMP(id self, SEL _cmd, id registry, id payload, id type, id completion) {
    @try {
        id dict = nil;
        @try { dict = [payload valueForKey:@"dictionaryPayload"]; } @catch (NSException *e) {}
        NSString *desc = dict ? [NSString stringWithFormat:@"%@", dict] : @"-";
        if (desc.length > 200) desc = [[desc substringToIndex:200] stringByAppendingString:@"..."];
        WADiagLog(@"密友·来电参数[PushKit推送]: type=%@ payload=%@", WACallStringVal(type) ?: @"-", desc);
    } @catch (NSException *e) {}
    if (gWACallOrigPushRegistry) {
        ((void (*)(id, SEL, id, id, id, id))gWACallOrigPushRegistry)(self, _cmd, registry, payload, type, completion);
    }
}

// +[VoIPPushKitNotifyService handleVoIPPushInfoContent:VoIPPushInfo:type:completion:]：只记录诊断参数
// enc=B48@0:8@16@24@32@?40 → 返回 BOOL，type 为对象参数，原样转发
static BOOL WACallPushKitHandleContentIMP(id self, SEL _cmd, id content, id pushInfo, id type, id completion) {
    @try {
        NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
        WACallExtract(pushInfo, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
        WADiagLog(@"密友·来电参数[PushKit内容]: type=%@ 来自=%@ 密友=%@ 类型=%@ roomID=%llu infoClass=%@",
                  WACallStringVal(type) ?: (type ? [type description] : @"-"),
                  sid.length ? sid : @"未知", WACallIsHiddenSid(sid) ? @"是" : @"否",
                  video ? @"视频" : @"语音", rid, pushInfo ? NSStringFromClass([pushInfo class]) : @"nil");
    } @catch (NSException *e) {}
    if (gWACallOrigPushKitHandleContent) {
        return ((BOOL (*)(id, SEL, id, id, id, id))gWACallOrigPushKitHandleContent)(self, _cmd, content, pushInfo, type, completion);
    }
    return NO;
}

// 前台通知展示/点击/远程推送回调：记录通知来源（trigger 类名区分远程/本地）与文案
// 密友相关（含文案/userInfo 命中密友 sid 或昵称，或近期密友来电窗口内的通话类通知）前台横幅直接拦截
static IMP gWACallOrigWillPresentNotif = NULL;
static IMP gWACallOrigDidReceiveResponse = NULL;
static IMP gWACallOrigDidReceiveRemoteNotif = NULL;

static BOOL WACallTextMentionsHidden(NSString *text) {
    if (!text.length || !WAConfig.shared.vaultEnabled) return NO;
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    if (!hidden.count) return NO;
    for (NSString *sid in hidden) {
        if (sid.length && [text rangeOfString:sid].location != NSNotFound) return YES;
        NSString *name = [WAFriendVault displayNameForSession:sid];
        if (name.length >= 2 && ![name isEqualToString:sid] && [text rangeOfString:name].location != NSNotFound) return YES;
    }
    return NO;
}

// 通用探测串：把对象/字典/模型里可读到的字符串与描述拼接起来，用于判断是否提及密友或通话文案
static NSString *WACallProbeText(id obj) {
    if (!obj) return @"";
    if ([obj isKindOfClass:[NSString class]]) return (NSString *)obj;
    NSMutableString *s = [NSMutableString string];
    @try {
        NSString *d = [obj description];
        if (d.length) [s appendString:d];
    } @catch (NSException *e) {}
    NSArray<NSString *> *keys = @[@"identifier", @"title", @"subtitle", @"body", @"userInfo", @"fromUser", @"fromUserName",
                                  @"category", @"threadIdentifier", @"soundName",
                                  @"m_nsFromUsr", @"m_nsToUsr", @"m_nsContent", @"m_nsMsgSource", @"m_nsPushContent",
                                  @"m_nsDesc", @"m_nsUserName", @"m_nsChatName", @"m_nsSender"];
    for (NSString *k in keys) {
        id v = WACallKV(obj, k);
        if (!v) continue;
        @try {
            if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
                [s appendFormat:@" %@", v];
            }
        } @catch (NSException *e) {}
    }
    if (s.length > 20000) s = [[s substringToIndex:20000] mutableCopy];
    return s;
}

// 密友来电相关本地通知兜底拦截：通话类且(提及密友 或 处于近期密友来电窗口) → 拦截；
// 或 近期密友来电窗口内提及密友的本地通知 → 拦截（防止未接/邀请类通知漏出）。
// 普通密友消息本地通知不在此处理，仍交给 WAConceal 的通知策略（拦截/伪装）。
static BOOL WACallShouldDropLocalNotifText(NSString *probe, NSString *ident, NSString *body, NSString *tag) {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultEnabled || !cfg.vaultCallHangupEnabled || !probe.length) return NO;
    BOOL callLike = WACallTextLikeCall(probe);
    BOOL hiddenHit = WACallTextMentionsHidden(probe);
    BOOL recent = WACallRecentlyHandledHiddenCall();
    if (callLike && (hiddenHit || recent)) {
        WADiagLog(@"密友·已拦截本地通知(%@): ident=%@ body=%@ 依据=%@", tag, ident ?: @"", body ?: @"",
                  hiddenHit ? @"提及密友" : @"近期密友来电通话类");
        return YES;
    }
    if (hiddenHit && recent) {
        WADiagLog(@"密友·已拦截本地通知(%@): ident=%@ body=%@ 依据=近期密友来电提及密友", tag, ident ?: @"", body ?: @"");
        return YES;
    }
    if (recent || hiddenHit) {
        NSString *shortProbe = probe.length > 100 ? [[probe substringToIndex:100] stringByAppendingString:@"..."] : probe;
        WADiagLog(@"密友·本地通知放行(%@): ident=%@ body=%@ 密友=%@ 通话类=%@ 内容=%@", tag, ident ?: @"", body ?: @"",
                  hiddenHit ? @"是" : @"否", callLike ? @"是" : @"否", shortProbe);
    }
    return NO;
}

// +[MMLocalNotificationUtil showLocalNotificationWithInfo:]：本地通知公共入口（来电邀请/未接提示最终经此提交）
static IMP gWACallOrigUtilShowInfo = NULL;
static void WACallUtilShowInfoIMP(id self, SEL _cmd, id info) {
    BOOL drop = NO;
    @try {
        NSString *probe = WACallProbeText(info);
        NSString *ident = WACallStringVal(WACallKV(info, @"identifier"));
        NSString *body = WACallStringVal(WACallKV(info, @"body"));
        drop = WACallShouldDropLocalNotifText(probe, ident, body, @"MMLocalNotificationUtil.showInfo");
    } @catch (NSException *e) {
        WADiagLog(@"密友·本地通知处理异常(showInfo): %@", e.reason);
    }
    if (!drop && gWACallOrigUtilShowInfo) {
        ((void (*)(id, SEL, id))gWACallOrigUtilShowInfo)(self, _cmd, info);
    }
}

// +[MMLocalNotificationUtil showLocalNotificationWithIdentifier:category:title:body:soundName:badge:userInfo:date:threadIdentifier:fromUserName:showHeadImage:customHeadImage:]
static IMP gWACallOrigUtilShowLong = NULL;
static void WACallUtilShowLongIMP(id self, SEL _cmd, id identifier, id category, id title, id body,
                                  id soundName, id badge, id userInfo, id date, id threadIdentifier,
                                  id fromUserName, id showHeadImage, id customHeadImage) {
    BOOL drop = NO;
    @try {
        NSMutableString *probe = [NSMutableString string];
        NSArray *parts = @[identifier ?: @"", category ?: @"", title ?: @"", body ?: @"", userInfo ?: @"", fromUserName ?: @""];
        for (id v in parts) {
            if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
                [probe appendFormat:@" %@", v];
            }
        }
        drop = WACallShouldDropLocalNotifText(probe, WACallStringVal(identifier), WACallStringVal(body), @"MMLocalNotificationUtil.show");
    } @catch (NSException *e) {
        WADiagLog(@"密友·本地通知处理异常(show): %@", e.reason);
    }
    if (!drop && gWACallOrigUtilShowLong) {
        ((void (*)(id, SEL, id, id, id, id, id, id, id, id, id, id, id, id))gWACallOrigUtilShowLong)
            (self, _cmd, identifier, category, title, body, soundName, badge, userInfo, date, threadIdentifier,
             fromUserName, showHeadImage, customHeadImage);
    }
}

// -[MMLocalNotificationMgr OnShowPush:isAlwaysShow:]：本地推送入口（wrap 为消息体）
static IMP gWACallOrigOnShowPush = NULL;
static void WACallOnShowPushIMP(id self, SEL _cmd, id wrap, BOOL isAlwaysShow) {
    BOOL drop = NO;
    @try {
        NSString *sid = WACallResolveSid(wrap, nil);
        BOOL hidden = WACallIsHiddenSid(sid);
        BOOL recent = WACallRecentlyHandledHiddenCall();
        NSString *probe = nil;
        if (recent || hidden) {
            probe = WACallProbeText(wrap);
            unsigned int mtype = 0;
            @try { mtype = [[wrap valueForKey:@"m_uiMessageType"] unsignedIntValue]; } @catch (NSException *e) {}
            NSString *shortProbe = probe.length > 140 ? [[probe substringToIndex:140] stringByAppendingString:@"..."] : probe;
            WADiagLog(@"密友·本地推送入口[OnShowPush]: 来自=%@ 密友=%@ type=%u isAlwaysShow=%d 内容=%@",
                      sid.length ? sid : @"未知", hidden ? @"是" : @"否", mtype, isAlwaysShow ? 1 : 0, shortProbe);
            drop = WACallShouldDropLocalNotifText(probe, nil, nil, @"OnShowPush");
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·本地推送入口处理异常: %@", e.reason);
    }
    if (!drop && gWACallOrigOnShowPush) {
        ((void (*)(id, SEL, id, BOOL))gWACallOrigOnShowPush)(self, _cmd, wrap, isAlwaysShow);
    }
}

static void WACallWillPresentNotifIMP(id self, SEL _cmd, id center, id notif, id completion) {
    BOOL suppressed = NO;
    @try {
        id req = WACallKV(notif, @"request");
        id content = WACallKV(req, @"content");
        id ident = WACallKV(req, @"identifier");
        id trigger = WACallKV(req, @"trigger");
        id userInfo = WACallKV(content, @"userInfo");
        NSString *title = WACallStringVal(WACallKV(content, @"title"));
        NSString *subtitle = WACallStringVal(WACallKV(content, @"subtitle"));
        NSString *body = WACallStringVal(WACallKV(content, @"body"));
        NSString *text = [NSString stringWithFormat:@"%@ %@ %@", title ?: @"", subtitle ?: @"", body ?: @""];
        NSString *uiDesc = nil;
        if (userInfo) {
            @try { uiDesc = [NSString stringWithFormat:@"%@", userInfo]; } @catch (NSException *e) { uiDesc = nil; }
        }
        BOOL hiddenHit = WACallTextMentionsHidden(text) || (uiDesc.length && WACallTextMentionsHidden(uiDesc));
        BOOL recent = WACallRecentlyHandledHiddenCall();
        BOOL callLike = WACallTextLikeCall(text) || (uiDesc.length && WACallTextLikeCall(uiDesc));
        NSString *tag = hiddenHit ? @"命中密友" : (recent ? @"近期密友来电" : @"普通");
        NSString *uiShort = uiDesc.length > 160 ? [[uiDesc substringToIndex:160] stringByAppendingString:@"..."] : (uiDesc ?: @"-");
        WADiagLog(@"密友·前台通知[%@]: ident=%@ title=%@ subtitle=%@ body=%@ trigger=%@ userInfo=%@",
                  tag, WACallStringVal(ident) ?: @"", title ?: @"", subtitle ?: @"", body ?: @"",
                  trigger ? NSStringFromClass([trigger class]) : @"nil", uiShort);
        if (WAConfig.shared.vaultEnabled && WAConfig.shared.vaultCallHangupEnabled) {
            if (hiddenHit || (recent && callLike)) {
                WADiagLog(@"密友·已拦截前台通知(%@): ident=%@", hiddenHit ? @"命中密友" : @"近期密友来电通话类",
                          WACallStringVal(ident) ?: @"");
                if (completion) {
                    void (^cb)(NSUInteger) = completion;
                    cb(0); // UNNotificationPresentationOptionNone
                }
                suppressed = YES;
            }
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·前台通知处理异常: %@", e.reason);
    }
    if (!suppressed && gWACallOrigWillPresentNotif) {
        ((void (*)(id, SEL, id, id, id))gWACallOrigWillPresentNotif)(self, _cmd, center, notif, completion);
    }
}

static void WACallDidReceiveResponseIMP(id self, SEL _cmd, id center, id response, id completion) {
    @try {
        id notif = WACallKV(response, @"notification");
        id req = WACallKV(notif, @"request");
        id content = WACallKV(req, @"content");
        id trigger = WACallKV(req, @"trigger");
        WADiagLog(@"密友·点击通知: ident=%@ title=%@ body=%@ trigger=%@ action=%@",
                  WACallStringVal(WACallKV(req, @"identifier")) ?: @"",
                  WACallStringVal(WACallKV(content, @"title")) ?: @"",
                  WACallStringVal(WACallKV(content, @"body")) ?: @"",
                  trigger ? NSStringFromClass([trigger class]) : @"nil",
                  WACallStringVal(WACallKV(response, @"actionIdentifier")) ?: @"-");
    } @catch (NSException *e) {}
    if (gWACallOrigDidReceiveResponse) {
        ((void (*)(id, SEL, id, id, id))gWACallOrigDidReceiveResponse)(self, _cmd, center, response, completion);
    }
}

static void WACallDidReceiveRemoteNotifIMP(id self, SEL _cmd, id app, id userInfo, id completion) {
    @try {
        NSString *desc = userInfo ? [NSString stringWithFormat:@"%@", userInfo] : @"-";
        if (desc.length > 300) desc = [[desc substringToIndex:300] stringByAppendingString:@"..."];
        WADiagLog(@"密友·收到远程推送: %@", desc);
    } @catch (NSException *e) {}
    if (gWACallOrigDidReceiveRemoteNotif) {
        ((void (*)(id, SEL, id, id, id))gWACallOrigDidReceiveRemoteNotif)(self, _cmd, app, userInfo, completion);
    }
}

static BOOL WACallHookNotificationDelegateClass(Class dcls) {
    if (!dcls) return NO;
    BOOL anyHooked = NO;
    SEL wsel = sel_registerName("userNotificationCenter:willPresentNotification:withCompletionHandler:");
    Method wm = class_getInstanceMethod(dcls, wsel);
    if (wm) {
        const char *wenc = method_getTypeEncoding(wm);
        IMP worig = method_getImplementation(wm);
        if (wenc && wenc[0] == 'v' && worig && worig != (IMP)WACallWillPresentNotifIMP) {
            gWACallOrigWillPresentNotif = worig;
            method_setImplementation(wm, (IMP)WACallWillPresentNotifIMP);
            WADiagLog(@"密友·已 hook 前台通知展示回调 delegate=%@ enc=%s", NSStringFromClass(dcls), wenc);
            anyHooked = YES;
        }
    }
    SEL rsel = sel_registerName("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:");
    Method rm = class_getInstanceMethod(dcls, rsel);
    if (rm) {
        const char *renc = method_getTypeEncoding(rm);
        IMP rorig = method_getImplementation(rm);
        if (renc && renc[0] == 'v' && rorig && rorig != (IMP)WACallDidReceiveResponseIMP) {
            gWACallOrigDidReceiveResponse = rorig;
            method_setImplementation(rm, (IMP)WACallDidReceiveResponseIMP);
            WADiagLog(@"密友·已 hook 点击通知回调 delegate=%@ enc=%s", NSStringFromClass(dcls), renc);
            anyHooked = YES;
        }
    }
    return anyHooked;
}

static BOOL WACallHookRemotePushDelegateClass(Class dcls) {
    if (!dcls) return NO;
    SEL sel = sel_registerName("application:didReceiveRemoteNotification:fetchCompletionHandler:");
    Method m = class_getInstanceMethod(dcls, sel);
    if (!m) return NO;
    const char *enc = method_getTypeEncoding(m);
    IMP orig = method_getImplementation(m);
    if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallDidReceiveRemoteNotifIMP) {
        gWACallOrigDidReceiveRemoteNotif = orig;
        method_setImplementation(m, (IMP)WACallDidReceiveRemoteNotifIMP);
        WADiagLog(@"密友·已 hook 远程推送回调 delegate=%@ enc=%s", NSStringFromClass(dcls), enc);
        return YES;
    }
    return NO;
}

static void WACallInstallNotifDelegateHooks(int attempt);

static void WACallInstallNotifDelegateHooks(int attempt) {
    BOOL ok = NO;
    @try {
        Class cc = NSClassFromString(@"UNUserNotificationCenter");
        SEL curSel = NSSelectorFromString(@"currentNotificationCenter");
        if (cc && [cc respondsToSelector:curSel]) {
            id center = ((id (*)(id, SEL))objc_msgSend)((id)cc, curSel);
            id del = center ? WACallKV(center, @"delegate") : nil;
            if (del) ok = WACallHookNotificationDelegateClass(object_getClass(del));
        }
        Class appCls = objc_getClass("UIApplication");
        id appObj = appCls ? ((id (*)(id, SEL))objc_msgSend)((id)appCls, sel_registerName("sharedApplication")) : nil;
        id appDel = appObj ? WACallKV(appObj, @"delegate") : nil;
        if (appDel) {
            Class acls = object_getClass(appDel);
            if (WACallHookRemotePushDelegateClass(acls)) ok = YES;
            if (!ok) ok = WACallHookNotificationDelegateClass(acls);
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·通知回调安装异常: %@", e.reason);
    }
    if (attempt >= 6) {
        if (!ok) WADiagLog(@"密友·未找到 前台通知展示回调（未安装）");
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WACallInstallNotifDelegateHooks(attempt + 1);
    });
}

// MonoServiceMsgMgr / VOIPMessageMgr 消息级诊断日志（只记录并转发，不改变行为）
static IMP gWACallOrigMonoProcessMsg = NULL;
static IMP gWACallOrigMonoProcessCancel = NULL;
static IMP gWACallOrigMsgOnAddMsgWrap = NULL;

static void WACallMonoProcessMsgIMP(id self, SEL _cmd, id msg) {
    @try {
        NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
        WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
        WADiagLog(@"密友·Monoservice消息[processMsg]: 来自=%@ 类型=%@ 密友=%@ roomID=%llu 状态=%@",
                  sid.length ? sid : @"未知", video ? @"视频" : @"语音", WACallIsHiddenSid(sid) ? @"是" : @"否", rid,
                  WACallStringVal(WACallKV(msg, @"m_uiStatus")) ?: @"-");
    } @catch (NSException *e) {}
    if (gWACallOrigMonoProcessMsg) ((void (*)(id, SEL, id))gWACallOrigMonoProcessMsg)(self, _cmd, msg);
}

static void WACallMonoProcessCancelIMP(id self, SEL _cmd, id msg) {
    @try {
        NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
        WACallExtract(msg, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
        WADiagLog(@"密友·Monoservice消息[processCancelMsg]: 来自=%@ 类型=%@ 密友=%@ roomID=%llu 状态=%@",
                  sid.length ? sid : @"未知", video ? @"视频" : @"语音", WACallIsHiddenSid(sid) ? @"是" : @"否", rid,
                  WACallStringVal(WACallKV(msg, @"m_uiStatus")) ?: @"-");
    } @catch (NSException *e) {}
    if (gWACallOrigMonoProcessCancel) ((void (*)(id, SEL, id))gWACallOrigMonoProcessCancel)(self, _cmd, msg);
}

static void WACallMsgOnAddMsgWrapIMP(id self, SEL _cmd, id msg, id wrap) {
    @try {
        id t = WACallKV(wrap, @"m_uiMessageType");
        if ([t respondsToSelector:@selector(unsignedIntValue)] && [t unsignedIntValue] == 50) {
            NSString *sid = nil; uint64_t rid = 0, rkey = 0; BOOL video = NO, ilink = NO;
            WACallExtract(wrap, nil, 0, 0, &sid, &rid, &rkey, &video, &ilink);
            WADiagLog(@"密友·通话消息[VOIPMessageMgr.OnAddMsg]: 来自=%@ 类型=%@ 密友=%@ roomID=%llu voipStatus=%@ roomid=%@ bubble=%@",
                      sid.length ? sid : @"未知", video ? @"视频" : @"语音", WACallIsHiddenSid(sid) ? @"是" : @"否", rid,
                      WACallStringVal(WACallKV(wrap, @"m_uiVoipStatus")) ?: @"-",
                      WACallStringVal(WACallKV(wrap, @"m_iVoipRoomid")) ?: @"-",
                      WACallStringVal(WACallKV(wrap, @"voipBubbleMsg")) ?: @"-");
        }
    } @catch (NSException *e) {}
    if (gWACallOrigMsgOnAddMsgWrap) ((void (*)(id, SEL, id, id))gWACallOrigMsgOnAddMsgWrap)(self, _cmd, msg, wrap);
}

#pragma mark - install

@implementation WACallGuard

+ (void)install {
    BOOL any = NO;
    Class invCls = objc_getClass("VoIPInvitationService");
    if (!invCls) {
        WADiagLog(@"密友·未找到 Voip 通话类（来电自动挂断不可用）");
    } else {
        {
            SEL sel = sel_registerName("handleInvitationInfo:withTalkingRoomID:talkingRoomKey:");
            Method m = class_getInstanceMethod(invCls, sel);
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
                WADiagLog(@"密友·VoIPInvitationService 无 handleInvitationInfo");
            }
        }
        {
            SEL sel = sel_registerName("handleInviteMonoMsg:withTalkingRoomID:talkingRoomKey:");
            Method m = class_getInstanceMethod(invCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallHandleInviteMonoIMP) {
                    gWACallOrigHandleInviteMono = orig;
                    method_setImplementation(m, (IMP)WACallHandleInviteMonoIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VoIPInvitationService handleInviteMonoMsg:withTalkingRoomID:talkingRoomKey: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 handleInviteMonoMsg:withTalkingRoomID:talkingRoomKey: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·VoIPInvitationService 无 handleInviteMonoMsg:withTalkingRoomID:talkingRoomKey:");
            }
        }
        {
            SEL sel = NSSelectorFromString(@"acceptInvitationWithInfo:");
            Method m = class_getInstanceMethod(invCls, sel);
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
            SEL sel = NSSelectorFromString(@"acceptInvitationWithInfo:needCloseCamera:");
            Method m = class_getInstanceMethod(invCls, sel);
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
            Method m = class_getInstanceMethod(invCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallCancelIMP) {
                    gWACallOrigCancel = orig;
                    method_setImplementation(m, (IMP)WACallCancelIMP);
                }
            }
        }
    }

    // VOIPMessageMgr：来电消息分发 / 展示入口（覆盖 8.0.75 的 1v1 语音视频来电）
    Class msgCls = objc_getClass("VOIPMessageMgr");
    if (msgCls) {
        {
            SEL sel = sel_registerName("handleInviteMonoMsg:");
            Method m = class_getClassMethod(msgCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallMsgMgrHandleInviteIMP) {
                    gWACallOrigMsgHandleInvite = orig;
                    method_setImplementation(m, (IMP)WACallMsgMgrHandleInviteIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VOIPMessageMgr +handleInviteMonoMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VOIPMessageMgr +handleInviteMonoMsg: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·VOIPMessageMgr 无 +handleInviteMonoMsg:");
            }
        }
        {
            SEL sel = sel_registerName("startVoipViewByVoipMonoMsg:");
            Method m = class_getClassMethod(msgCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'v' || enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallMsgMgrStartViewIMP) {
                    gWACallOrigMsgStartView = orig;
                    method_setImplementation(m, (IMP)WACallMsgMgrStartViewIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VOIPMessageMgr +startVoipViewByVoipMonoMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VOIPMessageMgr +startVoipViewByVoipMonoMsg: (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("onMonoServiceMsgHandleWithMsg:");
            Method m = class_getInstanceMethod(msgCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'v' || enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallMsgMgrOnHandleIMP) {
                    gWACallOrigMsgOnHandle = orig;
                    method_setImplementation(m, (IMP)WACallMsgMgrOnHandleIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VOIPMessageMgr -onMonoServiceMsgHandleWithMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VOIPMessageMgr -onMonoServiceMsgHandleWithMsg: (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("onMonoServiceMsgStartWithMsg:");
            Method m = class_getInstanceMethod(msgCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallMsgMgrOnStartIMP) {
                    gWACallOrigMsgOnStart = orig;
                    method_setImplementation(m, (IMP)WACallMsgMgrOnStartIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VOIPMessageMgr -onMonoServiceMsgStartWithMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VOIPMessageMgr -onMonoServiceMsgStartWithMsg: (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("onReceiveVoIPPushInfo:");
            Method m = class_getInstanceMethod(msgCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallMsgVoipPushIMP) {
                    gWACallOrigMsgVoipPushInfo = orig;
                    method_setImplementation(m, (IMP)WACallMsgVoipPushIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VOIPMessageMgr onReceiveVoIPPushInfo: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VOIPMessageMgr onReceiveVoIPPushInfo: (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("OnAddMsg:MsgWrap:");
            Method m = class_getInstanceMethod(msgCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallMsgOnAddMsgWrapIMP) {
                    gWACallOrigMsgOnAddMsgWrap = orig;
                    method_setImplementation(m, (IMP)WACallMsgOnAddMsgWrapIMP);
                    WADiagLog(@"密友·已 hook VOIPMessageMgr OnAddMsg:MsgWrap: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VOIPMessageMgr OnAddMsg:MsgWrap: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·VOIPMessageMgr 无 OnAddMsg:MsgWrap:");
            }
        }
    } else {
        WADiagLog(@"密友·未找到 VOIPMessageMgr（1v1 来电消息入口不可用）");
    }

    // MonoServiceMsgMgr：VoipMonoMsg（type=50）邀请/本地通知入口（视频通话消息路径兜底）
    Class monoCls = objc_getClass("MonoServiceMsgMgr");
    if (monoCls) {
        {
            SEL sel = sel_registerName("processInviteMsg:");
            Method m = class_getInstanceMethod(monoCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'v' || enc[0] == 'B' || enc[0] == 'c') && orig && orig != (IMP)WACallMonoInviteIMP) {
                    gWACallOrigMonoInvite = orig;
                    method_setImplementation(m, (IMP)WACallMonoInviteIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook MonoServiceMsgMgr processInviteMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MonoServiceMsgMgr processInviteMsg: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·MonoServiceMsgMgr 无 processInviteMsg:");
            }
        }
        {
            SEL sel = sel_registerName("showLocalNotificationWithMsg:repeatVibration:silently:");
            Method m = class_getInstanceMethod(monoCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallMonoLocalNotifSilentIMP) {
                    gWACallOrigMonoLocalNotifSilent = orig;
                    method_setImplementation(m, (IMP)WACallMonoLocalNotifSilentIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook MonoServiceMsgMgr showLocalNotificationWithMsg:repeatVibration:silently: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MonoServiceMsgMgr showLocalNotification(silent) (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("showLocalNotificationWithMsg:repeatVibration:");
            Method m = class_getInstanceMethod(monoCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallMonoLocalNotifIMP) {
                    gWACallOrigMonoLocalNotif = orig;
                    method_setImplementation(m, (IMP)WACallMonoLocalNotifIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook MonoServiceMsgMgr showLocalNotificationWithMsg:repeatVibration: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MonoServiceMsgMgr showLocalNotification(2参) (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("processMsg:");
            Method m = class_getInstanceMethod(monoCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && strcmp(enc, "v24@0:8@16") == 0 && orig && orig != (IMP)WACallMonoProcessMsgIMP) {
                    gWACallOrigMonoProcessMsg = orig;
                    method_setImplementation(m, (IMP)WACallMonoProcessMsgIMP);
                    WADiagLog(@"密友·已 hook MonoServiceMsgMgr processMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MonoServiceMsgMgr processMsg: (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("processCancelMsg:");
            Method m = class_getInstanceMethod(monoCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && strcmp(enc, "v24@0:8@16") == 0 && orig && orig != (IMP)WACallMonoProcessCancelIMP) {
                    gWACallOrigMonoProcessCancel = orig;
                    method_setImplementation(m, (IMP)WACallMonoProcessCancelIMP);
                    WADiagLog(@"密友·已 hook MonoServiceMsgMgr processCancelMsg: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MonoServiceMsgMgr processCancelMsg: (enc=%s)", enc ?: "nil");
                }
            }
        }
    } else {
        WADiagLog(@"密友·未找到 MonoServiceMsgMgr（VoipMonoMsg 邀请/通知入口不可用）");
    }

    // VoipUIManager：来电窗口打开兜底（语音/视频最终展示入口）
    Class uiWinCls = objc_getClass("VoipUIManager");
    if (uiWinCls) {
        {
            SEL sel = sel_registerName("openAudioWindowWithContext:");
            Method m = class_getInstanceMethod(uiWinCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallOpenWindowIMP) {
                    gWACallOrigOpenAudio = orig;
                    method_setImplementation(m, (IMP)WACallOpenWindowIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VoipUIManager openAudioWindowWithContext: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoipUIManager openAudioWindowWithContext: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·VoipUIManager 无 openAudioWindowWithContext:");
            }
        }
        {
            SEL sel = sel_registerName("openVideoWindowWithContext:");
            Method m = class_getInstanceMethod(uiWinCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallOpenWindowIMP) {
                    gWACallOrigOpenVideo = orig;
                    method_setImplementation(m, (IMP)WACallOpenWindowIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VoipUIManager openVideoWindowWithContext: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoipUIManager openVideoWindowWithContext: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·VoipUIManager 无 openVideoWindowWithContext:");
            }
        }
        {
            SEL sel = sel_registerName("openWindowWithContext:");
            Method m = class_getInstanceMethod(uiWinCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'B' || enc[0] == 'v' || enc[0] == 'c') && orig && orig != (IMP)WACallOpenWindowBoolIMP) {
                    gWACallOrigOpenWindow = orig;
                    method_setImplementation(m, (IMP)WACallOpenWindowBoolIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VoipUIManager openWindowWithContext: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoipUIManager openWindowWithContext: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·VoipUIManager 无 openWindowWithContext:");
            }
        }
        {
            SEL sel = sel_registerName("checkAndOpenVoipCallerViewByCallKit");
            Method m = class_getInstanceMethod(uiWinCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && strcmp(enc, "v16@0:8") == 0 && orig && orig != (IMP)WACallCheckCallerViewIMP) {
                    gWACallOrigCheckCallerView = orig;
                    method_setImplementation(m, (IMP)WACallCheckCallerViewIMP);
                    WADiagLog(@"密友·已 hook VoipUIManager checkAndOpenVoipCallerViewByCallKit enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoipUIManager checkAndOpenVoipCallerViewByCallKit (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("openVoipCallerViewByCallKitWithContact:");
            Method m = class_getInstanceMethod(uiWinCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && strcmp(enc, "v24@0:8@16") == 0 && orig && orig != (IMP)WACallOpenCallerViewIMP) {
                    gWACallOrigOpenCallerView = orig;
                    method_setImplementation(m, (IMP)WACallOpenCallerViewIMP);
                    WADiagLog(@"密友·已 hook VoipUIManager openVoipCallerViewByCallKitWithContact: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoipUIManager openVoipCallerViewByCallKitWithContact: (enc=%s)", enc ?: "nil");
                }
            }
        }
        {
            SEL sel = sel_registerName("displayViopCard");
            Method m = class_getInstanceMethod(uiWinCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && strcmp(enc, "v16@0:8") == 0 && orig && orig != (IMP)WACallDisplayViopCardIMP) {
                    gWACallOrigDisplayViopCard = orig;
                    method_setImplementation(m, (IMP)WACallDisplayViopCardIMP);
                    WADiagLog(@"密友·已 hook VoipUIManager displayViopCard enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoipUIManager displayViopCard (enc=%s)", enc ?: "nil");
                }
            }
        }
    } else {
        WADiagLog(@"密友·未找到 VoipUIManager（来电窗口兜底不可用）");
    }

    // PushKit 来电上报（CallKit / 本地推送之前）
    Class pkCls = objc_getClass("VoIPPushKitNotifyService");
    if (pkCls) {
        SEL sel = sel_registerName("reportIncomingCallFromUser:ofType:withMsg:isPushKit:isMultitalk:");
        Method m = class_getInstanceMethod(pkCls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallPushKitReportIMP) {
                gWACallOrigPushKitReport = orig;
                method_setImplementation(m, (IMP)WACallPushKitReportIMP);
                any = YES;
                WADiagLog(@"密友·已 hook VoIPPushKitNotifyService reportIncomingCallFromUser:... enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 PushKit reportIncomingCall (enc=%s)", enc ?: "nil");
            }
        } else {
            WADiagLog(@"密友·VoIPPushKitNotifyService 无 reportIncomingCallFromUser:...");
        }
        {
            SEL sel = sel_registerName("handleVoIPPushInfoContent:VoIPPushInfo:type:completion:");
            Method m = class_getClassMethod(pkCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && (enc[0] == 'B' || enc[0] == 'v' || enc[0] == 'c') && orig && orig != (IMP)WACallPushKitHandleContentIMP) {
                    gWACallOrigPushKitHandleContent = orig;
                    method_setImplementation(m, (IMP)WACallPushKitHandleContentIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook VoIPPushKitNotifyService handleVoIPPushInfoContent: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 VoIPPushKitNotifyService handleVoIPPushInfoContent: (enc=%s)", enc ?: "nil");
                }
            }
        }
    }
    Class pushSvcCls = objc_getClass("VoIPPushService");
    if (pushSvcCls) {
        SEL sel = sel_registerName("pushRegistry:didReceiveIncomingPushWithPayload:forType:withCompletionHandler:");
        Method m = class_getInstanceMethod(pushSvcCls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallPushRegistryIMP) {
                gWACallOrigPushRegistry = orig;
                method_setImplementation(m, (IMP)WACallPushRegistryIMP);
                any = YES;
                WADiagLog(@"密友·已 hook VoIPPushService pushRegistry: enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 VoIPPushService pushRegistry: (enc=%s)", enc ?: "nil");
            }
        } else {
            WADiagLog(@"密友·VoIPPushService 无 pushRegistry:didReceiveIncomingPushWithPayload:...");
        }
    }
    Class cxCls = objc_getClass("VoipCXMgr");
    if (cxCls) {
        SEL sel = sel_registerName("reportIncomingCallFromUser:ofType:withMsg:isPushKit:displayName:completion:");
        Method m = class_getInstanceMethod(cxCls, sel);
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            IMP orig = method_getImplementation(m);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallCXReportIMP) {
                gWACallOrigCXReport = orig;
                method_setImplementation(m, (IMP)WACallCXReportIMP);
                any = YES;
                WADiagLog(@"密友·已 hook VoipCXMgr reportIncomingCallFromUser:... enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 VoipCXMgr reportIncomingCall (enc=%s)", enc ?: "nil");
            }
        } else {
            WADiagLog(@"密友·VoipCXMgr 无 reportIncomingCallFromUser:...");
        }
    }
    Class lnCls = objc_getClass("MMLocalNotificationMgr");
    if (lnCls) {
        SEL sel5 = sel_registerName("showPushWithMessageWrap:identifier:fireDate:isFromVoipPush:shouldSilent:");
        Method m5 = class_getInstanceMethod(lnCls, sel5);
        if (m5) {
            const char *enc = method_getTypeEncoding(m5);
            IMP orig = method_getImplementation(m5);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallLocalPush5IMP) {
                gWACallOrigLocalPush5 = orig;
                method_setImplementation(m5, (IMP)WACallLocalPush5IMP);
                any = YES;
                WADiagLog(@"密友·已 hook MMLocalNotificationMgr showPush...isFromVoipPush:shouldSilent: enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 MMLocalNotificationMgr showPush(5参) (enc=%s)", enc ?: "nil");
            }
        }
        SEL sel4 = sel_registerName("showPushWithMessageWrap:fireDate:isFromVoipPush:");
        Method m4 = class_getInstanceMethod(lnCls, sel4);
        if (m4) {
            const char *enc = method_getTypeEncoding(m4);
            IMP orig = method_getImplementation(m4);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallLocalPush4IMP) {
                gWACallOrigLocalPush4 = orig;
                method_setImplementation(m4, (IMP)WACallLocalPush4IMP);
                any = YES;
                WADiagLog(@"密友·已 hook MMLocalNotificationMgr showPush...isFromVoipPush: enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 MMLocalNotificationMgr showPush(4参) (enc=%s)", enc ?: "nil");
            }
        }
        SEL selPush = sel_registerName("onReceiveVoIPPushInfo:");
        Method mPush = class_getInstanceMethod(lnCls, selPush);
        if (mPush) {
            const char *enc = method_getTypeEncoding(mPush);
            IMP orig = method_getImplementation(mPush);
            if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallLocalNotifVoipPushIMP) {
                gWACallOrigLocalNotifVoipPushInfo = orig;
                method_setImplementation(mPush, (IMP)WACallLocalNotifVoipPushIMP);
                any = YES;
                WADiagLog(@"密友·已 hook MMLocalNotificationMgr onReceiveVoIPPushInfo: enc=%s", enc);
            } else {
                WADiagLog(@"密友·跳过 MMLocalNotificationMgr onReceiveVoIPPushInfo: (enc=%s)", enc ?: "nil");
            }
        }
        {
            SEL sel = sel_registerName("OnShowPush:isAlwaysShow:");
            Method m = class_getInstanceMethod(lnCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallOnShowPushIMP) {
                    gWACallOrigOnShowPush = orig;
                    method_setImplementation(m, (IMP)WACallOnShowPushIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook MMLocalNotificationMgr OnShowPush:isAlwaysShow: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MMLocalNotificationMgr OnShowPush:isAlwaysShow: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·MMLocalNotificationMgr 无 OnShowPush:isAlwaysShow:");
            }
        }
    } else {
        WADiagLog(@"密友·未找到 MMLocalNotificationMgr（来电本地推送拦截不可用）");
    }
    Class lnuCls = objc_getClass("MMLocalNotificationUtil");
    if (lnuCls) {
        {
            SEL sel = sel_registerName("showLocalNotificationWithInfo:");
            Method m = class_getClassMethod(lnuCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallUtilShowInfoIMP) {
                    gWACallOrigUtilShowInfo = orig;
                    method_setImplementation(m, (IMP)WACallUtilShowInfoIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook MMLocalNotificationUtil showLocalNotificationWithInfo: enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MMLocalNotificationUtil showLocalNotificationWithInfo: (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·MMLocalNotificationUtil 无 showLocalNotificationWithInfo:");
            }
        }
        {
            SEL sel = sel_registerName("showLocalNotificationWithIdentifier:category:title:body:soundName:badge:userInfo:date:threadIdentifier:fromUserName:showHeadImage:customHeadImage:");
            Method m = class_getClassMethod(lnuCls, sel);
            if (m) {
                const char *enc = method_getTypeEncoding(m);
                IMP orig = method_getImplementation(m);
                if (enc && enc[0] == 'v' && orig && orig != (IMP)WACallUtilShowLongIMP) {
                    gWACallOrigUtilShowLong = orig;
                    method_setImplementation(m, (IMP)WACallUtilShowLongIMP);
                    any = YES;
                    WADiagLog(@"密友·已 hook MMLocalNotificationUtil showLocalNotificationWithIdentifier:... enc=%s", enc);
                } else {
                    WADiagLog(@"密友·跳过 MMLocalNotificationUtil showLocalNotificationWithIdentifier:... (enc=%s)", enc ?: "nil");
                }
            } else {
                WADiagLog(@"密友·MMLocalNotificationUtil 无 showLocalNotificationWithIdentifier:...（长参）");
            }
        }
    } else {
        WADiagLog(@"密友·未找到 MMLocalNotificationUtil（本地通知兜底不可用）");
    }

    // 通知代理（UNUserNotificationCenter.delegate / App delegate）初始化晚于插件构造，延迟重试安装
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WACallInstallNotifDelegateHooks(0);
    });

    if (any) {
        WADiagLog(@"密友·已 hook 来电自动挂断");
    }
}

@end
