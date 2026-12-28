#import "WACore.h"
#import "WAConfig.h"
#import "WAAIClient.h"
#import "WASettingsUI.h"
#import "WAChatInfoToggle.h"
#import "WAChatBarButton.h"
#import "WAFriendVault.h"
#import "WAConceal.h"
#import "WACallGuard.h"
#import "WAUnreadGuard.h"
#import "WAMemory.h"
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <string.h>
#include <stdio.h>
#include <execinfo.h>
#include <dlfcn.h>

// ---- 崩溃取证：把未捕获异常 / 致命信号写入 diag.txt，便于真机定位闪退 ----
static int gWACrashFD = -1;

static void WASigHandler(int sig, siginfo_t *info, void *ucontext) {
    const char *name = "SIG?";
    switch (sig) {
        case SIGSEGV: name = "SIGSEGV(野指针/越界)"; break;
        case SIGABRT: name = "SIGABRT(abort/异常终止)"; break;
        case SIGBUS: name = "SIGBUS(内存访问错位)"; break;
        case SIGILL: name = "SIGILL(非法指令)"; break;
        case SIGTRAP: name = "SIGTRAP(断点/编译器陷阱)"; break;
        case SIGFPE: name = "SIGFPE(算术异常)"; break;
        default: break;
    }
    char buf[160];
    (void)ucontext;
    int n = snprintf(buf, sizeof(buf), "\n!!! 致命信号 %d %s addr=%p\n",
                     sig, name, info ? info->si_addr : NULL);
    if (n > 0 && gWACrashFD >= 0) {
        ssize_t r = write(gWACrashFD, buf, (size_t)n);
        (void)r;
    }
    // 追加调用栈（模块+偏移），便于从崩溃现场的偏移反查具体代码行
    void *frames[32];
    int nf = backtrace(frames, 32);
    for (int i = 0; i < nf; i++) {
        char line[240];
        Dl_info di;
        int m = 0;
        if (dladdr(frames[i], &di) && di.dli_fname) {
            const char *base = strrchr(di.dli_fname, '/');
            base = base ? base + 1 : di.dli_fname;
            unsigned long off = (unsigned long)((char *)frames[i] - (char *)di.dli_fbase);
            m = snprintf(line, sizeof(line), "  #%d %s+0x%lx\n", i, base, off);
        } else {
            m = snprintf(line, sizeof(line), "  #%d %p\n", i, frames[i]);
        }
        if (m > 0 && gWACrashFD >= 0) {
            ssize_t r = write(gWACrashFD, line, (size_t)m);
            (void)r;
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void WAExceptionHandler(NSException *e) {
    NSString *msg = [NSString stringWithFormat:@"\n!!! 未捕获异常: %@ | reason=%@\nstack:\n%@\n",
                     e.name, e.reason,
                     [[e callStackSymbols] componentsJoinedByString:@"\n"]];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:WADiagFilePath()];
    if (fh) {
        [fh seekToEndOfFile];
        NSData *d = [msg dataUsingEncoding:NSUTF8StringEncoding];
        [fh writeData:(d.length > 8000 ? [d subdataWithRange:NSMakeRange(0, 8000)] : d)];
        [fh closeFile];
    }
}

static void WAInstallCrashLogger(void) {
    NSSetUncaughtExceptionHandler(&WAExceptionHandler);
    gWACrashFD = open([WADiagFilePath() fileSystemRepresentation], O_WRONLY | O_APPEND | O_CREAT, 0644);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = WASigHandler;
    sa.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigemptyset(&sa.sa_mask);
    for (int sig = 0; sig < 5; sig++) {
        int s = (int[]){SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGTRAP}[sig];
        sigaction(s, &sa, NULL);
    }
}

static IMP gOrigAsyncOnAddMsg = NULL;
static IMP gOrigAddMsg = NULL;
static IMP gOrigOnAddMsg = NULL;
static IMP gOrigAsyncOnAddMsgForSession = NULL;

static void WAAsyncOnAddMsg(id self, SEL _cmd, id arg1, id wrap) {
    if (gOrigAsyncOnAddMsg) ((void (*)(id, SEL, id, id))gOrigAsyncOnAddMsg)(self, _cmd, arg1, wrap);
    @try { [[WACore shared] handleIncomingWrap:wrap sessionHint:WAStringOrEmpty(arg1) isOutgoingHook:NO]; }
    @catch (NSException *e) { WA_LOG(@"处理新消息异常: %@", e.reason); }
}

static void WAAddMsg(id self, SEL _cmd, id arg1, id wrap) {
    if (gOrigAddMsg) ((void (*)(id, SEL, id, id))gOrigAddMsg)(self, _cmd, arg1, wrap);
    @try { [[WACore shared] handleIncomingWrap:wrap sessionHint:WAStringOrEmpty(arg1) isOutgoingHook:YES]; }
    @catch (NSException *e) { WA_LOG(@"处理 AddMsg 异常: %@", e.reason); }
}

static void WAOnAddMsg(id self, SEL _cmd, id arg1, id wrap) {
    if (gOrigOnAddMsg) ((void (*)(id, SEL, id, id))gOrigOnAddMsg)(self, _cmd, arg1, wrap);
    @try { [[WACore shared] handleIncomingWrap:wrap sessionHint:WAStringOrEmpty(arg1) isOutgoingHook:NO]; }
    @catch (NSException *e) { WA_LOG(@"处理 OnAddMsg 异常: %@", e.reason); }
}

static void WAAsyncOnAddMsgForSession(id self, SEL _cmd, id arg1, id wrap, BOOL notify) {
    if (gOrigAsyncOnAddMsgForSession) ((void (*)(id, SEL, id, id, BOOL))gOrigAsyncOnAddMsgForSession)(self, _cmd, arg1, wrap, notify);
    @try { [[WACore shared] handleIncomingWrap:wrap sessionHint:WAStringOrEmpty(arg1) isOutgoingHook:NO]; }
    @catch (NSException *e) { WA_LOG(@"处理 AsyncOnAddMsgForSession 异常: %@", e.reason); }
}

static IMP gOrigFormTextMsg = NULL;

// 文件传输助手测试：用户在「文件传输助手」里自己发出的文本，被视作"对方发来"的消息触发 AI 回复。
// 挂在 BaseMsgContentLogicController -FormTextMsg:withText:（返回 CMessageWrap*），
// 本插件发消息走 CMessageMgr -AddMsg:MsgWrap:，不经过这里，因此天然不会自触发循环。
static id WAFormTextMsgIMP(id self, SEL _cmd, id arg1, id arg2) {
    id ret = ((id (*)(id, SEL, id, id))gOrigFormTextMsg)(self, _cmd, arg1, arg2);
    @try {
        NSString *session = nil;
        SEL chatSel = sel_registerName("GetChatName");
        if ([self respondsToSelector:chatSel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(self, chatSel);
            if ([v isKindOfClass:[NSString class]]) session = v;
        }
        if (!session.length && ret) {
            id t = [ret valueForKey:@"m_nsToUsr"];
            if ([t isKindOfClass:[NSString class]]) session = t;
        }
        if ([[session lowercaseString] isEqualToString:@"filehelper"]) {
            NSString *text = nil;
            if (ret) {
                id c = [ret valueForKey:@"m_nsContent"];
                if ([c isKindOfClass:[NSString class]]) text = c;
            }
            if (!text.length && [arg2 isKindOfClass:[NSString class]]) text = arg2;
            if (text.length) {
                WADiagLog(@"文件传输助手测试: 捕获我发送的文本 len=%lu", (unsigned long)text.length);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    @try { [[WACore shared] handleFileHelperTestText:text]; }
                    @catch (NSException *e) { WADiagLog(@"文件传输助手测试处理异常: %@", e.reason); }
                });
            }
        }
    } @catch (NSException *e) {
        WADiagLog(@"文件传输助手测试 hook 异常: %@", e.reason);
    }
    return ret;
}

static void WAInstallHook(Class cls, SEL sel, IMP replacement, IMP *originOut) {
    if (!cls || !sel || !replacement) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        WADiagLog(@"未找到选择器 %@ (类 %@)，跳过", NSStringFromSelector(sel), NSStringFromClass(cls));
        WA_LOG(@"未找到选择器 %@ (类 %@)，跳过", NSStringFromSelector(sel), NSStringFromClass(cls));
        return;
    }
    IMP orig = method_getImplementation(m);
    if (orig == replacement) return;
    if (originOut) *originOut = orig;
    class_replaceMethod(cls, sel, replacement, method_getTypeEncoding(m));
    WADiagLog(@"已安装 hook: %@ %@", NSStringFromClass(cls), NSStringFromSelector(sel));
    WA_LOG(@"已安装 hook: %@ %@", NSStringFromClass(cls), NSStringFromSelector(sel));
}

static void WACollectViewControllers(UIViewController *vc, NSMutableSet *seen, NSMutableArray *out) {
    if (!vc || [seen containsObject:vc]) return;
    [seen addObject:vc];
    [out addObject:vc];
    if ([vc isKindOfClass:[UINavigationController class]]) {
        for (UIViewController *c in ((UINavigationController *)vc).viewControllers) {
            WACollectViewControllers(c, seen, out);
        }
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        for (UIViewController *c in ((UITabBarController *)vc).viewControllers) {
            WACollectViewControllers(c, seen, out);
        }
    }
    for (UIViewController *c in vc.childViewControllers) WACollectViewControllers(c, seen, out);
    if (vc.presentedViewController) WACollectViewControllers(vc.presentedViewController, seen, out);
}

static NSString *gWALastChatSession = nil;

void WARecordChatSession(NSString *session) {
    if (![session isKindOfClass:[NSString class]] || !session.length || session.length > 128) return;
    BOOL changed = ![gWALastChatSession isEqualToString:session];
    gWALastChatSession = [session copy];
    if (changed) {
        NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
        [ud setObject:gWALastChatSession forKey:@"WeChatAI.lastChatSession"];
        [ud synchronize];
        WADiagLog(@"记住最近聊天会话: %@", gWALastChatSession);
    }
}

static NSString *WACachedChatSession(void) {
    if (!gWALastChatSession.length) {
        gWALastChatSession = [[NSUserDefaults standardUserDefaults] stringForKey:@"WeChatAI.lastChatSession"];
    }
    return gWALastChatSession;
}

NSString *WAFindCurrentChatSession(void) {
    Class chatVC = objc_getClass("BaseMsgContentViewController");
    if (chatVC) {
        NSMutableArray<UIViewController *> *all = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            WACollectViewControllers(w.rootViewController, seen, all);
        }
        UIViewController *found = nil;
        for (UIViewController *vc in all) {
            if ([vc isKindOfClass:chatVC]) { found = vc; break; }
        }
        if (found) {
            @try {
                NSString *live = nil;
                if ([found respondsToSelector:@selector(GetChatName)]) {
                    NSString *name = ((id (*)(id, SEL))objc_msgSend)(found, @selector(GetChatName));
                    if (name.length) live = name;
                }
                if (!live.length) {
                    id contact = nil;
                    @try { contact = [found valueForKey:@"m_contact"]; } @catch (NSException *e) {}
                    if (contact) {
                        NSString *uid = [contact valueForKey:@"m_nsUsrName"];
                        if (uid.length) live = uid;
                    }
                }
                if (!live.length) {
                    NSString *cn = [found valueForKey:@"m_nsChatName"];
                    if (cn.length) live = cn;
                }
                if (live.length) {
                    WARecordChatSession(live);
                    return live;
                }
            } @catch (NSException *e) {}
        }
    }
    // 回退：设置页以模态/全屏打开时，聊天页控制器可能已经不在窗口层级里（或被盖住），
    // 使用最近一次进入过的聊天会话，保证「将当前聊天设为密友 / 隐藏当前聊天 / 记忆 / 风格画像」等仍然可用。
    NSString *cached = WACachedChatSession();
    if (cached.length) {
        static NSString *gLastFallbackLogged = nil;
        if (![gLastFallbackLogged isEqualToString:cached]) {
            gLastFallbackLogged = [cached copy];
            WADiagLog(@"当前聊天探测: 实时未找到聊天页，回退最近聊天会话 %@", cached);
        }
        return cached;
    }
    return nil;
}

@interface WACore ()
@property (nonatomic, strong) NSMutableSet<NSString *> *inFlight;
- (void)processIncomingMessage:(WAMessage *)m session:(NSString *)session wrap:(id)wrap;
- (void)handleFileHelperTestText:(NSString *)text;
- (void)deliverFileHelperMedia:(WAMessage *)msg wrap:(id)wrap attempt:(NSInteger)attempt delay:(NSTimeInterval)delay;
- (BOOL)isRealMediaFilePath:(NSString *)path;
- (void)startProactiveTimer;
- (void)checkProactiveTopics;
- (void)generateProactiveForSession:(NSString *)session;
- (void)sendReplyBubbles:(NSString *)text toSession:(NSString *)session;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *lastReplyAt;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *handledMsgKeys;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *lastSummaryAt;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *recentOutgoing;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *fileHelperCaptured;
@end

@implementation WACore

+ (instancetype)shared {
    static WACore *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[WACore alloc] init]; });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _inFlight = [NSMutableSet set];
        _lastReplyAt = [NSMutableDictionary dictionary];
        _handledMsgKeys = [NSMutableDictionary dictionary];
        _lastSummaryAt = [NSMutableDictionary dictionary];
        _recentOutgoing = [NSMutableArray array];
        _fileHelperCaptured = [NSMutableDictionary dictionary];
    }
    return self;
}

- (NSString *)selfWxid {
    return [WAHistory.shared selfWxid];
}

- (NSString *)currentChatSession {
    return WAFindCurrentChatSession();
}

- (void)installHooks {
    Class msgMgr = objc_getClass("CMessageMgr");
    WAInstallHook(msgMgr, @selector(AsyncOnAddMsg:MsgWrap:), (IMP)WAAsyncOnAddMsg, &gOrigAsyncOnAddMsg);
    WAInstallHook(msgMgr, @selector(OnAddMsg:MsgWrap:), (IMP)WAOnAddMsg, &gOrigOnAddMsg);
    WAInstallHook(msgMgr, @selector(AsyncOnAddMsgForSession:MsgWrap:NewMsgArriveNotify:), (IMP)WAAsyncOnAddMsgForSession, &gOrigAsyncOnAddMsgForSession);
    [WAChatInfoToggle install];
    [WAChatBarButton install];
    [WAFriendVault install];
    [WAConceal install];
    [WACallGuard install];
    [WAUnreadGuard install];
    // 文件传输助手测试入口：捕获用户自己发出的文本
    Class logicCls = objc_getClass("BaseMsgContentLogicController");
    if (logicCls) {
        SEL formSel = sel_registerName("FormTextMsg:withText:");
        Method fm = class_getInstanceMethod(logicCls, formSel);
        if (fm) {
            gOrigFormTextMsg = method_getImplementation(fm);
            method_setImplementation(fm, (IMP)WAFormTextMsgIMP);
            WADiagLog(@"文件传输助手测试 hook: BaseMsgContentLogicController -FormTextMsg:withText: enc=%s",
                      method_getTypeEncoding(fm));
        } else {
            WADiagLog(@"文件传输助手测试: BaseMsgContentLogicController 无 -FormTextMsg:withText:（该版本可能点击发送走其他路径）");
        }
    } else {
        WADiagLog(@"文件传输助手测试: 未找到 BaseMsgContentLogicController");
    }
    [self startProactiveTimer];
    if (WAConfig.shared.floatingButton) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [WASettingsUI showFloatingButtonIfNeeded];
        });
    }
}

- (NSString *)messageKeyForMessage:(WAMessage *)m session:(NSString *)session {
    if (!m || !session.length) return nil;
    if (m.svrID > 0) return [NSString stringWithFormat:@"%@#s%lld", session, m.svrID];
    if (m.localID > 0) return [NSString stringWithFormat:@"%@#l%u#%@", session, m.localID, m.senderId ?: @""];
    return [NSString stringWithFormat:@"%@#t%.0f#%lu#%@", session, m.timestamp,
            (unsigned long)m.text.length, m.senderId ?: @""];
}

- (NSString *)resolveSessionFromHint:(NSString *)hint wrap:(id)wrap isSelf:(BOOL)isSelf {
    NSString *from = WAStringOrEmpty([wrap valueForKey:@"m_nsFromUsr"]);
    NSString *to = WAStringOrEmpty([wrap valueForKey:@"m_nsToUsr"]);
    NSString *room = WAStringOrEmpty([wrap valueForKey:@"m_nsChatRoomUserName"]);
    if (hint.length && ([hint containsString:@"@chatroom"] || [hint hasPrefix:@"wxid_"] || [hint hasPrefix:@"gh_"])) {
        return hint;
    }
    if (room.length) return room;
    if ([from containsString:@"@chatroom"]) return from;
    if (isSelf && to.length) return to;
    if (from.length) return from;
    if (to.length) return to;
    return hint;
}

- (BOOL)isMentionedMe:(id)wrap {
    NSString *me = [self selfWxid];
    if (!me.length) return NO;
    NSString *src = WAStringOrEmpty([wrap valueForKey:@"m_nsMsgSource"]);
    if (src.length && [src containsString:me]) return YES;
    NSString *content = WAStringOrEmpty([wrap valueForKey:@"m_nsContent"]);
    return [content containsString:@"@我"] || [content containsString:@"@所有人"];
}

- (BOOL)isRealMediaFilePath:(NSString *)path {
    if (!path.length) return NO;
    if ([path rangeOfString:@"/cacheimg/"].location != NSNotFound) return NO;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attr) return NO;
    return [[attr objectForKey:NSFileSize] longLongValue] > 100;
}

- (void)deliverFileHelperMedia:(WAMessage *)msg wrap:(id)wrap attempt:(NSInteger)attempt delay:(NSTimeInterval)delay {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        @try {
            BOOL isVideo = (msg.messageType == 43);
            // 每次都重新查找真实文件：刚发送的图片/视频可能还没写完磁盘
            if (isVideo) {
                NSString *vp = [WAHistory.shared realVideoPathFromWrap:wrap];
                if (vp.length && ![vp isEqualToString:msg.videoPath]) {
                    msg.videoPath = vp;
                    if (attempt > 0) WADiagLog(@"文件传输助手测试: 第%ld次重试找到视频=%@", (long)attempt, vp.lastPathComponent);
                }
            } else {
                NSString *ip = [WAHistory.shared realImagePathFromWrap:wrap];
                if (ip.length && ![ip isEqualToString:msg.imagePath]) {
                    msg.imagePath = ip;
                    if (attempt > 0) WADiagLog(@"文件传输助手测试: 第%ld次重试找到原图=%@", (long)attempt, ip.lastPathComponent);
                }
            }
            BOOL gotReal = isVideo ? [self isRealMediaFilePath:msg.videoPath] : [self isRealMediaFilePath:msg.imagePath];
            if (gotReal && attempt < 2) {
                // 文件刚出现时可能还在写入（甚至稍后被微信改名/重写），等它稳定 1.5s 再读，避免读到半截文件解码失败
                NSString *rp = isVideo ? msg.videoPath : msg.imagePath;
                NSDate *mod = [[[NSFileManager defaultManager] attributesOfItemAtPath:rp error:nil] objectForKey:NSFileModificationDate];
                NSTimeInterval age = mod ? -[mod timeIntervalSinceNow] : 999;
                if (age < 1.5) {
                    WADiagLog(@"文件传输助手测试: %@刚写入磁盘(%.1fs)，1.0s 后确认稳定", isVideo ? @"视频" : @"原图", age < 0 ? 0 : age);
                    [self deliverFileHelperMedia:msg wrap:wrap attempt:attempt + 1 delay:1.0];
                    return;
                }
            }
            if (!gotReal && attempt < 2) {
                NSTimeInterval next = (attempt == 0) ? 1.2 : 2.2;
                WADiagLog(@"文件传输助手测试: %@尚未落盘，%.1fs 后重试(第%ld次)", isVideo ? @"视频" : @"原图", next, (long)attempt + 1);
                [self deliverFileHelperMedia:msg wrap:wrap attempt:attempt + 1 delay:next];
                return;
            }
            if (isVideo) {
                WADiagLog(@"文件传输助手测试: 视频本地路径=%@ 封面=%@",
                          msg.videoPath.length ? msg.videoPath.lastPathComponent : @"(未找到)",
                          msg.imagePath.length ? msg.imagePath.lastPathComponent : @"(未找到)");
            } else {
                WADiagLog(@"文件传输助手测试: 图片本地路径=%@", msg.imagePath.length ? msg.imagePath.lastPathComponent : @"(未找到)");
            }
            [self processIncomingMessage:msg session:@"filehelper" wrap:nil];
        } @catch (NSException *e) {
            WADiagLog(@"文件传输助手媒体测试处理异常: %@", e.reason);
        }
    });
}

- (void)handleIncomingWrap:(id)wrap sessionHint:(NSString *)sessionHint isOutgoingHook:(BOOL)isOutgoingHook {
    if (!wrap) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.enabled) return;
    // 密友/隐藏会话收到任意消息（包括 type=50 通话记录/未接来电气泡）后，
    // 会 累加未读并可能在会话列表/Tab/应用图标上出现角标，这里统一延时清零。
    if (cfg.vaultEnabled) {
        @try { [WAUnreadGuard scheduleClearSoon]; } @catch (NSException *e) {}
    }
    unsigned int type = [[wrap valueForKey:@"m_uiMessageType"] unsignedIntValue];
    if (type != 1 && type != 3 && type != 43 && type != 47) {
        static BOOL loggedUnsupported[256];
        if (type < 256 && !loggedUnsupported[type]) {
            loggedUnsupported[type] = YES;
            NSString *sHint = WAStringOrEmpty(sessionHint);
            WADiagLog(@"忽略未处理消息类型: type=%u session=%@", type, sHint);
        }
        return;
    }
    if (type == 1) {
        NSString *content = WAStringOrEmpty([wrap valueForKey:@"m_nsContent"]);
        if (!content.length) return;
    }

    WAMessage *m = [WAHistory.shared messageFromWrap:wrap session:@""];
    if (!m) return;
    NSString *session = [self resolveSessionFromHint:sessionHint wrap:wrap isSelf:m.isSelf];
    if (!session.length) return;
    m.session = session;

    // 文件传输助手测试：用户在文件传输助手里自己发出的图片/视频，也当作“对方发来的”触发 AI 回复
    if ((type == 3 || type == 43) && m.isSelf && [[session lowercaseString] isEqualToString:@"filehelper"]) {
        BOOL isVideo = (type == 43);
        WADiagLog(@"文件传输助手测试: 捕获我发送的%@", isVideo ? @"视频" : @"图片");
        WAMessage *mediaMsg = [[WAMessage alloc] init];
        mediaMsg.session = @"filehelper";
        mediaMsg.senderId = @"filehelper";
        mediaMsg.senderName = @"对方";
        mediaMsg.text = isVideo ? @"[视频]" : @"[图片]";
        mediaMsg.isSelf = NO;
        mediaMsg.isAI = NO;
        mediaMsg.timestamp = [[NSDate date] timeIntervalSince1970];
        mediaMsg.messageType = type;
        mediaMsg.imagePath = m.imagePath;
        mediaMsg.videoPath = m.videoPath;
        // 真实图片/视频可能延迟落盘：0.8s 后检查，未找到则重试最多 2 次（累计约 4.2s），期间优先用真实文件替换缩略图
        [self deliverFileHelperMedia:mediaMsg wrap:wrap attempt:0 delay:0.8];
        return;
    }

    // 识别本插件刚发出的消息，避免自触发循环
    if (m.isSelf) {
        @synchronized (self.recentOutgoing) {
            for (NSDictionary *item in self.recentOutgoing) {
                NSDate *when = item[@"at"];
                if (when && -[when timeIntervalSinceNow] < 12 &&
                    [item[@"text"] isEqualToString:m.text] &&
                    [item[@"session"] isEqualToString:session]) {
                    m.isAI = YES;
                    break;
                }
            }
        }
    }
    if (m.isSelf || m.isAI) {
        // 文件传输助手测试：用户自己发的文本会先被 FormTextMsg 钩子当作“对方消息”收下，
        // 宿主随后还会回调一次真实的自发消息；跳过后者的自发副本，避免历史里同一句话
        // 同时出现 user / assistant 两份，模型会误当成自己说过的话而照抄。
        if (m.isSelf && type == 1 && [[session lowercaseString] isEqualToString:@"filehelper"]) {
            BOOL captured = NO;
            @synchronized (self.fileHelperCaptured) {
                NSDate *at = self.fileHelperCaptured[m.text];
                if (at && -[at timeIntervalSinceNow] < 12) {
                    captured = YES;
                    [self.fileHelperCaptured removeObjectForKey:m.text];
                }
            }
            if (captured) {
                WADiagLog(@"文件传输助手测试: 跳过自发副本 %@", m.text);
                return;
            }
        }
        [WAHistory.shared appendMessage:m];
        return;
    }
    [self processIncomingMessage:m session:session wrap:wrap];
}

// 文件传输助手测试：用户自己发出的文本当作"对方消息"走完整自动回复链路
- (void)handleFileHelperTestText:(NSString *)text {
    if (!text.length) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.enabled) { WADiagLog(@"文件传输助手测试跳过: 插件未启用"); return; }
    @synchronized (self.fileHelperCaptured) {
        NSDate *now = [NSDate date];
        self.fileHelperCaptured[text] = now;
        if (self.fileHelperCaptured.count > 40) {
            for (NSString *k in [self.fileHelperCaptured copy]) {
                if (-[self.fileHelperCaptured[k] timeIntervalSinceNow] > 60) [self.fileHelperCaptured removeObjectForKey:k];
            }
        }
    }
    WAMessage *m = [[WAMessage alloc] init];
    m.session = @"filehelper";
    m.senderId = @"filehelper";
    m.senderName = @"对方";
    m.text = text;
    m.isSelf = NO;
    m.isAI = NO;
    m.timestamp = [[NSDate date] timeIntervalSince1970];
    m.messageType = 1;
    [self processIncomingMessage:m session:@"filehelper" wrap:nil];
}

- (void)processIncomingMessage:(WAMessage *)m session:(NSString *)session wrap:(id)wrap {
    WAConfig *cfg = WAConfig.shared;
    if (!m || !session.length) return;
    if (!m.isSelf) WADiagLog(@"收到文本消息: session=%@ len=%lu", session, (unsigned long)m.text.length);

    // 识别本插件刚发出的消息，避免自触发循环
    if (m.isSelf) {
        @synchronized (self.recentOutgoing) {
            for (NSDictionary *item in self.recentOutgoing) {
                NSDate *when = item[@"at"];
                if (when && -[when timeIntervalSinceNow] < 12 &&
                    [item[@"text"] isEqualToString:m.text] &&
                    [item[@"session"] isEqualToString:session]) {
                    m.isAI = YES;
                    break;
                }
            }
        }
    }
    if (m.isSelf || m.isAI) {
        [WAHistory.shared appendMessage:m];
        return;
    }
    // 消息级去重：同一消息可能经 AsyncOnAddMsg / AsyncOnAddMsgForSession 多次回调；
    // 以 (session + svrID/localID/时间戳) 为键去重，替代原先"整会话 8 秒冷却"，
    // 这样用户连续发不同消息都能逐条回复，而不是只回第一条。
    {
        NSString *mk = [self messageKeyForMessage:m session:session];
        if (mk.length) {
            NSDate *now = [NSDate date];
            NSTimeInterval window = MAX(cfg.cooldownSeconds, 15.0);
            BOOL dup = NO;
            @synchronized (self.handledMsgKeys) {
                NSDate *seen = self.handledMsgKeys[mk];
                if (seen && -[seen timeIntervalSinceNow] < window) {
                    dup = YES;
                } else {
                    self.handledMsgKeys[mk] = now;
                    if (self.handledMsgKeys.count > 300) {
                        NSMutableArray *stale = [NSMutableArray array];
                        for (NSString *k in self.handledMsgKeys) {
                            NSDate *d = self.handledMsgKeys[k];
                            if (-[d timeIntervalSinceNow] > 300) [stale addObject:k];
                        }
                        [self.handledMsgKeys removeObjectsForKeys:stale];
                    }
                }
            }
            if (dup) {
                WADiagLog(@"跳过: 同一消息重复回调 %@", session);
                return;
            }
        }
    }
    [WAHistory.shared appendMessage:m];

    BOOL isGroup = [session containsString:@"@chatroom"];

    // 群聊总结命令优先于普通自动回复
    if (cfg.summaryEnabled && cfg.summaryTrigger.length &&
        [m.text hasPrefix:cfg.summaryTrigger]) {
        NSInteger count = cfg.summaryMessageCount;
        NSString *arg = [[m.text substringFromIndex:cfg.summaryTrigger.length]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (arg.length) {
            NSInteger n = [arg integerValue];
            if (n >= 3 && n <= 500) count = n;
        }
        [self triggerSummaryForSession:session count:count];
        return;
    }

    if (!cfg.autoReplyEnabled) {
        WADiagLog(@"跳过: 自动回复总开关已关闭 %@", session);
        return;
    }
    // 仅对官方托管接口强制要求 API Key；自建/中转接口允许空 Key（由服务端决定是否鉴权）
    static NSArray<NSString *> *kWAKeyRequiredHosts = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kWAKeyRequiredHosts = @[@"api.deepseek.com", @"api.openai.com", @"api.anthropic.com"];
    });
    BOOL keyRequired = NO;
    for (NSString *h in kWAKeyRequiredHosts) {
        if ([cfg.baseURL containsString:h]) { keyRequired = YES; break; }
    }
    if (keyRequired && !cfg.apiKey.length) {
        WADiagLog(@"跳过: API Key 未填（%@）", cfg.baseURL);
        return;
    }
    if (!cfg.apiKey.length) {
        WADiagLog(@"提示: API Key 为空，继续请求 %@", cfg.baseURL);
    }
    if (![cfg isSessionAllowed:session]) {
        WADiagLog(@"跳过: 会话未启用 %@", session);
        return;
    }
    if (isGroup && !cfg.allowGroups) {
        WADiagLog(@"跳过: 群聊回复已关闭 %@", session);
        return;
    }
    if (isGroup && cfg.onlyWhenMentioned && ![self isMentionedMe:wrap]) {
        WADiagLog(@"跳过: 群聊仅@我时回复 %@", session);
        return;
    }
    if (![cfg matchesKeyword:m.text]) {
        WADiagLog(@"跳过: 未命中关键词 %@", session);
        return;
    }
    WADiagLog(@"触发自动回复: session=%@ model=%@ baseURL=%@", session, cfg.model, cfg.baseURL);

    @synchronized (self.inFlight) {
        if ([self.inFlight containsObject:session]) {
            WADiagLog(@"跳过: 上一条回复仍在处理 %@", session);
            return;
        }
        [self.inFlight addObject:session];
    }

    double delay = MAX(0, cfg.replyDelaySeconds);
    WAMessage *trigger = m;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        [[WAAIClient shared] chatForSession:session onMessage:trigger completion:^(NSString *reply, NSError *error) {
            @synchronized (self.inFlight) { [self.inFlight removeObject:session]; }
            if (error) {
                WADiagLog(@"AI 请求失败: %@ | %@", session, error.localizedDescription);
                WA_LOG(@"会话 %@ AI 请求失败: %@", session, error.localizedDescription);
                return;
            }
            WADiagLog(@"AI 请求成功: %@ replyLen=%lu", session, (unsigned long)reply.length);
            self.lastReplyAt[session] = [NSDate date];
            NSString *finalText = reply;
            if (cfg.replyMaxLength > 0 && finalText.length > cfg.replyMaxLength) {
                finalText = [finalText substringToIndex:cfg.replyMaxLength];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [self sendReplyBubbles:finalText toSession:session];
            });
            // 长期记忆每 3 轮更新一次（内部节流）；风格画像缺失时自动学习
            // 文件传输助手是测试会话，学习记忆/风格只会把测试输入当口癖，跳过
            if (![[session lowercaseString] isEqualToString:@"filehelper"]) {
                [[WAMemory shared] updateMemoryForSession:session force:NO completion:nil];
                if (cfg.styleMimicEnabled && ![[WAMemory shared] styleForSession:session].length) {
                    NSArray<NSString *> *samples = [[WAMemory shared] mySamplesForSession:session limit:60];
                    if (samples.count >= 10) [[WAMemory shared] learnStyleForSession:session completion:nil];
                }
            }
        }];
    });
}

// 把一条较长回复按换行拆成 2~3 条微信气泡，更像真人打字发送
- (void)sendReplyBubbles:(NSString *)text toSession:(NSString *)session {
    if (!text.length || !session.length) return;
    WAConfig *cfg = WAConfig.shared;
    NSArray<NSString *> *bubbles = @[text];
    if (cfg.multiBubbleEnabled) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (NSString *raw in [text componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
            NSString *t = [raw stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length) [parts addObject:t];
        }
        if (parts.count >= 2) {
            if (parts.count > 3) {
                NSString *head = [[parts subarrayWithRange:NSMakeRange(0, 2)] componentsJoinedByString:@"\n"];
                NSString *rest = [[parts subarrayWithRange:NSMakeRange(2, parts.count - 2)] componentsJoinedByString:@" "];
                bubbles = @[head, rest];
            } else {
                bubbles = parts;
            }
        }
    }
    [self sendText:bubbles[0] toSession:session];
    NSTimeInterval extra = 0;
    for (NSUInteger i = 1; i < bubbles.count; i++) {
        NSString *b = bubbles[i];
        extra += 0.6 + MIN(1.0, b.length * 0.04);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(extra * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self sendText:b toSession:session];
        });
    }
}

#pragma mark - 主动发起话题

- (void)startProactiveTimer {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        @try { [strongSelf checkProactiveTopics]; } @catch (NSException *e) { WADiagLog(@"主动话题检查异常: %@", e.reason); }
        [strongSelf startProactiveTimer];
    });
}

- (void)checkProactiveTopics {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.enabled || !cfg.proactiveEnabled || !cfg.autoReplyEnabled) return;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    NSDate *now = [NSDate date];
    NSInteger hour = [[NSCalendar currentCalendar] component:NSCalendarUnitHour fromDate:now];
    if (hour < 8 || hour >= 23) return;   // 夜间不主动打扰
    NSTimeInterval idleNeed = MAX(1.0, cfg.proactiveIdleHours) * 3600.0;
    for (NSString *session in [cfg.allowedSessions copy]) {
        if (!session.length || [session containsString:@"@chatroom"]) continue;
        if ([[session lowercaseString] isEqualToString:@"filehelper"]) continue;
        NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:1];
        WAMessage *last = hist.lastObject;
        if (!last) continue;
        NSTimeInterval idle = now.timeIntervalSince1970 - last.timestamp;
        if (idle < idleNeed || idle > 72 * 3600) continue;
        BOOL busy = NO;
        @synchronized (self.inFlight) { busy = [self.inFlight containsObject:session]; }
        if (busy) continue;
        if ([[WAMemory shared] consumeProactiveQuotaForSession:session maxPerDay:MAX(1, cfg.proactiveDailyMax)]) {
            [self generateProactiveForSession:session];
        }
    }
}

- (void)triggerProactiveForSession:(NSString *)session {
    if (!session.length) return;
    if (![[WAMemory shared] consumeProactiveQuotaForSession:session maxPerDay:MAX(1, WAConfig.shared.proactiveDailyMax)]) {
        WADiagLog(@"主动话题跳过: 今日配额已用完 %@", session);
        return;
    }
    [self generateProactiveForSession:session];
}

- (void)generateProactiveForSession:(NSString *)session {
    WADiagLog(@"主动话题生成中: %@", session);
    [[WAAIClient shared] proactiveMessageForSession:session completion:^(NSString *text, NSError *error) {
        if (error || !text.length) {
            WADiagLog(@"主动话题生成失败: %@ | %@", session, error.localizedDescription);
            [[WAMemory shared] rollbackProactiveQuotaForSession:session];
            return;
        }
        NSString *t = text.length > 120 ? [text substringToIndex:120] : text;
        WADiagLog(@"主动发起话题: %@ -> %@", session, t);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self sendReplyBubbles:t toSession:session];
        });
    }];
}

- (void)sendText:(NSString *)text toSession:(NSString *)session {
    if (!text.length || !session.length) return;
    WADiagLog(@"发送回复: session=%@ len=%lu", session, (unsigned long)text.length);
    @try {
        Class wrapCls = objc_getClass("CMessageWrap");
        if (!wrapCls) { WADiagLog(@"发送失败: 未找到 CMessageWrap"); WA_LOG(@"CMessageWrap 构造失败"); return; }
        // CMessageWrap 的 initWithMsgType: 是实例方法（q16 = long），按宿主 FormTextMsg:withText: 的调用方式 alloc/init
        id obj = ((id (*)(id, SEL))objc_msgSend)((id)wrapCls, sel_registerName("alloc"));
        if (!obj) { WADiagLog(@"发送失败: CMessageWrap alloc 返回 nil"); return; }
        id wrap = ((id (*)(id, SEL, long long))objc_msgSend)(obj, sel_registerName("initWithMsgType:"), 1LL);
        if (!wrap) { WADiagLog(@"发送失败: CMessageWrap initWithMsgType: 返回 nil"); WA_LOG(@"CMessageWrap 构造失败"); return; }
        WADiagLog(@"发送步骤: init 完成 wrap=%@", NSStringFromClass([wrap class]));

        NSString *me = [self selfWxid];
        if (!me.length) {
            // 兜底：MMContext.currentContext.userName（宿主 FormTextMsg 用的就是它）
            @try {
                id ctxCls = objc_getClass("MMContext");
                id ctx = ((id (*)(id, SEL))objc_msgSend)(ctxCls, sel_registerName("currentContext"));
                id un = [ctx valueForKey:@"userName"];
                if ([un isKindOfClass:[NSString class]] && [(NSString *)un length]) me = un;
            } @catch (NSException *e) {}
        }
        if (!me.length) WADiagLog(@"发送警告: 自身 wxid 为空，m_nsFromUsr 将为空");
        if (![wrap respondsToSelector:@selector(setM_nsFromUsr:)] ||
            ![wrap respondsToSelector:@selector(setM_nsToUsr:)] ||
            ![wrap respondsToSelector:@selector(setM_nsContent:)] ||
            ![wrap respondsToSelector:@selector(setM_uiStatus:)]) {
            WADiagLog(@"发送失败: CMessageWrap 缺少必要 setter");
            return;
        }
        [wrap setM_nsFromUsr:me];
        [wrap setM_nsContent:text];
        [wrap setM_nsToUsr:session];
        WADiagLog(@"发送步骤: from=%@ to=%@ len=%lu", me, session, (unsigned long)text.length);

        id center = ((id (*)(id, SEL))objc_msgSend)(objc_getClass("MMServiceCenter"), sel_registerName("defaultCenter"));
        unsigned int ts = (unsigned int)time(NULL);
        // 取证（8.0.81 FormTextMsg:withText: @0x2dfd5c）：GenSendMsgTimeWithChatName: 返回的是
        // 原始 uint32 时间戳（x0 直接送入 setM_uiCreateTime:），不是 NSNumber/对象指针。
        // v1.7.4 误按 id 调 isKindOfClass: 解引用时间戳 → SIGSEGV(闪退)。
        Class newSessionCls = objc_getClass("MMNewSessionMgr");
        if (center && newSessionCls) {
            id sessionMgr = ((id (*)(id, SEL, id))objc_msgSend)(center, sel_registerName("getService:"), (id)newSessionCls);
            if (sessionMgr && [sessionMgr respondsToSelector:@selector(GenSendMsgTimeWithChatName:)]) {
                unsigned int gen = ((unsigned int (*)(id, SEL, id))objc_msgSend)(
                    sessionMgr, sel_registerName("GenSendMsgTimeWithChatName:"), session);
                if (gen > 1000000U) ts = gen;
            }
        }
        [wrap setM_uiCreateTime:ts];
        [wrap setM_uiStatus:1];
        WADiagLog(@"发送步骤: 时间戳=%u，准备取 CMessageMgr", ts);

        Class cmCls = objc_getClass("CMessageMgr");
        id msgMgr = (center && cmCls) ? ((id (*)(id, SEL, id))objc_msgSend)(center, sel_registerName("getService:"), (id)cmCls) : nil;
        if (!msgMgr) { WADiagLog(@"发送失败: CMessageMgr 服务获取失败"); WA_LOG(@"CMessageMgr 服务获取失败"); return; }
        if (![msgMgr respondsToSelector:@selector(AddMsg:MsgWrap:)]) {
            WADiagLog(@"发送失败: CMessageMgr 无 AddMsg:MsgWrap:"); return;
        }
        WADiagLog(@"发送步骤: 调用 AddMsg:MsgWrap: msgMgr=%@", NSStringFromClass([msgMgr class]));
        ((void (*)(id, SEL, id, id))objc_msgSend)(msgMgr, sel_registerName("AddMsg:MsgWrap:"), session, wrap);
        WADiagLog(@"已调用 AddMsg:MsgWrap: 发送 -> %@ status=1 ts=%u", session, ts);

        @synchronized (self.recentOutgoing) {
            [self.recentOutgoing addObject:@{@"session": session, @"text": text, @"at": [NSDate date]}];
            if (self.recentOutgoing.count > 40) [self.recentOutgoing removeObjectsInRange:NSMakeRange(0, self.recentOutgoing.count - 40)];
        }
        WAMessage *record = [[WAMessage alloc] init];
        record.session = session;
        record.senderId = [self selfWxid];
        record.senderName = @"我";
        record.text = text;
        record.isSelf = YES;
        record.isAI = YES;
        record.timestamp = ts;
        [WAHistory.shared appendMessage:record];
        WA_LOG(@"已发送回复到 %@ (长度 %lu)", session, (unsigned long)text.length);
    } @catch (NSException *e) {
        WADiagLog(@"发送异常: %@", e.reason);
        WA_LOG(@"发送消息失败: %@", e.reason);
    }
}

- (void)triggerSummaryForSession:(NSString *)session count:(NSInteger)count {
    if (!session.length) return;
    WAConfig *cfg = WAConfig.shared;
    @synchronized (self.inFlight) {
        if ([self.inFlight containsObject:session]) return;
        NSDate *last = self.lastSummaryAt[session];
        if (last && -[last timeIntervalSinceNow] < 10) return;
        [self.inFlight addObject:session];
    }
    [[WAAIClient shared] summarizeSession:session count:count completion:^(NSString *summary, NSError *error) {
        @synchronized (self.inFlight) { [self.inFlight removeObject:session]; }
        self.lastSummaryAt[session] = [NSDate date];
        if (error) {
            WA_LOG(@"总结失败: %@", error.localizedDescription);
            if ([NSThread isMainThread]) {
                UIAlertController *al = [UIAlertController alertControllerWithTitle:@"AI 聊天总结"
                    message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
                [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleCancel handler:nil]];
                [UIApplication.sharedApplication.keyWindow.rootViewController presentViewController:al animated:YES completion:nil];
            }
            return;
        }
        if (cfg.summarySendToChat) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [self sendText:summary toSession:session];
            });
        } else if ([NSThread isMainThread]) {
            UIAlertController *al = [UIAlertController alertControllerWithTitle:@"AI 聊天总结"
                message:summary preferredStyle:UIAlertControllerStyleAlert];
            [al addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
            [UIApplication.sharedApplication.keyWindow.rootViewController presentViewController:al animated:YES completion:nil];
        }
    }];
}

@end

static BOOL WARegisterInPluginCenter(void) {
    Class mgrCls = objc_getClass("WCPluginsMgr");
    if (!mgrCls) {
        WADiagLog(@"未找到插件收纳管理类，待重试");
        return NO;
    }
    id mgr = ((id (*)(id, SEL))objc_msgSend)((id)mgrCls, @selector(sharedInstance));
    SEL regSel = @selector(registerControllerWithTitle:version:controller:);
    if (mgr && [mgr respondsToSelector:regSel]) {
        ((void (*)(id, SEL, NSString *, NSString *, NSString *))objc_msgSend)
            (mgr, regSel, @"WeChat AI 助手", @"1.11.15", @"WASettingsViewController");
        WADiagLog(@"已注册到插件收纳页: WeChat AI 助手 1.11.15");
        WA_LOG(@"已注册到插件收纳页: WeChat AI 助手 1.11.15");
        return YES;
    }
    WADiagLog(@"插件收纳管理类未就绪，待重试");
    return NO;
}

static void WARegisterWithRetry(int attempt) {
    if (WARegisterInPluginCenter()) return;
    if (attempt >= 2) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WARegisterWithRetry(attempt + 1);
    });
}

__attribute__((constructor)) static void WAEntry(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary *hostInfo = [[NSBundle mainBundle] infoDictionary];
        NSString *hostVer = hostInfo[@"CFBundleShortVersionString"] ?: @"?";
        NSString *hostBuild = hostInfo[@"CFBundleVersion"] ?: @"?";
        WADiagLog(@"启动 WeChatAI v1.11.15（宿主微信 %@ build %@）", hostVer, hostBuild);
        WA_LOG(@"启动，注入微信进程");
        WAInstallCrashLogger();
        WADiagLog(@"崩溃取证已启用: diag=%@", WADiagFilePath());
        [[WACore shared] installHooks];
        // 延迟到插件收纳模块初始化完成后再注册入口，成功后不重复注册
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            WARegisterWithRetry(0);
        });
    });
}
