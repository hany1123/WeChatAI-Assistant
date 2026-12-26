#import "WAHistory.h"
#import "WAConfig.h"

@implementation WAMessage
- (NSDictionary *)toDict {
    return @{
        @"session": self.session ?: @"",
        @"senderId": self.senderId ?: @"",
        @"senderName": self.senderName ?: @"",
        @"text": self.text ?: @"",
        @"isSelf": @(self.isSelf),
        @"isAI": @(self.isAI),
        @"timestamp": @(self.timestamp),
        @"svrID": @(self.svrID),
        @"localID": @(self.localID),
        @"messageType": @(self.messageType)
    };
}
+ (instancetype)fromDict:(NSDictionary *)d {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    WAMessage *m = [[WAMessage alloc] init];
    m.session = WAStringOrEmpty(d[@"session"]);
    m.senderId = WAStringOrEmpty(d[@"senderId"]);
    m.senderName = WAStringOrEmpty(d[@"senderName"]);
    m.text = WAStringOrEmpty(d[@"text"]);
    m.isSelf = [d[@"isSelf"] boolValue];
    m.isAI = [d[@"isAI"] boolValue];
    m.timestamp = [d[@"timestamp"] doubleValue];
    m.svrID = [d[@"svrID"] longLongValue];
    m.localID = [d[@"localID"] unsignedIntValue];
    m.messageType = [d[@"messageType"] unsignedIntValue];
    return m;
}
@end

@interface WAHistory ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableArray<WAMessage *> *> *buffers;
@property (nonatomic, strong) NSMutableSet<NSString *> *seenKeys;
@end

@implementation WAHistory

+ (instancetype)shared {
    static WAHistory *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[WAHistory alloc] init];
    });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _buffers = [NSMutableDictionary dictionary];
        _seenKeys = [NSMutableSet set];
        [self loadAllFromDisk];
    }
    return self;
}

- (NSString *)pathForSession:(NSString *)session {
    return [WAHistoryDirPath() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@.json", WAFileNameFromSession(session)]];
}

- (void)loadAllFromDisk {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = WAHistoryDirPath();
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray *files = [fm contentsOfDirectoryAtPath:dir error:nil];
    for (NSString *f in files) {
        if (![f hasSuffix:@".json"]) continue;
        NSData *data = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:f]];
        if (!data.length) continue;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *arr = nil;
        NSString *sess = nil;
        if ([obj isKindOfClass:[NSDictionary class]]) {
            id msgs = obj[@"messages"];
            if ([msgs isKindOfClass:[NSArray class]]) arr = msgs;
            NSString *ss = obj[@"session"];
            if ([ss isKindOfClass:[NSString class]] && ss.length) sess = ss;
        } else if ([obj isKindOfClass:[NSArray class]]) {
            arr = obj;   // 兼容旧格式（纯数组）
        }
        if (!arr.count) continue;
        if (!sess.length) sess = [f stringByDeletingPathExtension];
        NSMutableArray *msgs = [NSMutableArray array];
        for (id x in arr) {
            WAMessage *m = [WAMessage fromDict:x];
            if (m && m.text.length) {
                if (!m.session.length) m.session = sess;
                [msgs addObject:m];
            }
        }
        if (msgs.count) {
            [self.buffers setObject:msgs forKey:sess];
            for (WAMessage *m in msgs) [self.seenKeys addObject:[self keyForMessage:m]];
        }
    }
}

- (NSString *)keyForMessage:(WAMessage *)m {
    if (m.svrID > 0) return [NSString stringWithFormat:@"s:%lld", m.svrID];
    return [NSString stringWithFormat:@"l:%@:%u:%.0f:%@", m.session, m.localID, m.timestamp, m.text];
}

- (void)persistSession:(NSString *)session {
    if (!WAConfig.shared.persistHistory) return;
    NSArray *arr = self.buffers[session];
    if (!arr.count) return;
    NSMutableArray *dicts = [NSMutableArray arrayWithCapacity:arr.count];
    for (WAMessage *m in arr) {
        if ([m isKindOfClass:[WAMessage class]]) [dicts addObject:[m toDict]];
    }
    if (!dicts.count) return;
    NSDictionary *payload = @{@"session": session ?: @"", @"messages": dicts};
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (data) [data writeToFile:[self pathForSession:session] atomically:YES];
}

- (void)appendMessage:(WAMessage *)msg {
    if (!msg || !msg.session.length || !msg.text.length) return;
    @synchronized (self) {
        NSString *key = [self keyForMessage:msg];
        if ([self.seenKeys containsObject:key]) return;
        [self.seenKeys addObject:key];
        if (self.seenKeys.count > 4000) {
            [self.seenKeys removeAllObjects];
            for (NSArray *arr in self.buffers.allValues) {
                for (WAMessage *m in arr) [self.seenKeys addObject:[self keyForMessage:m]];
            }
        }
        NSMutableArray *arr = self.buffers[msg.session];
        if (!arr) {
            arr = [NSMutableArray array];
            self.buffers[msg.session] = arr;
        }
        [arr addObject:msg];
        NSInteger cap = MAX(WAConfig.shared.historyMaxMessages * 2, WAConfig.shared.summaryMessageCount + 20);
        cap = MAX(cap, 80);
        if (arr.count > cap) {
            [arr removeObjectsInRange:NSMakeRange(0, arr.count - cap)];
        }
        [self persistSession:msg.session];
    }
}

- (NSArray<WAMessage *> *)recentMessagesForSession:(NSString *)session limit:(NSInteger)limit {
    @synchronized (self) {
        NSArray *arr = self.buffers[session];
        if (!arr || arr.count == 0) return @[];
        NSArray *sorted = [arr sortedArrayUsingComparator:^NSComparisonResult(WAMessage *a, WAMessage *b) {
            if (a.timestamp < b.timestamp) return NSOrderedAscending;
            if (a.timestamp > b.timestamp) return NSOrderedDescending;
            if (a.localID < b.localID) return NSOrderedAscending;
            if (a.localID > b.localID) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        return limit > 0 && sorted.count > limit ? [sorted subarrayWithRange:NSMakeRange(sorted.count - limit, limit)] : sorted;
    }
}

- (void)clearSession:(NSString *)session {
    @synchronized (self) {
        [self.buffers removeObjectForKey:session];
        [[NSFileManager defaultManager] removeItemAtPath:[self pathForSession:session] error:nil];
    }
}

- (NSArray<NSString *> *)knownSessions {
    @synchronized (self) {
        return [self.buffers.allKeys sortedArrayUsingSelector:@selector(compare:)];
    }
}

#pragma mark - 从微信本机消息列表补拉历史

- (NSString *)displayNameForSender:(NSString *)senderId {
    if (!senderId.length) return @"对方";
    id center = [objc_getClass("MMServiceCenter") defaultCenter];
    id contactMgr = [center performSelector:@selector(getService:) withObject:objc_getClass("CContactMgr")];
    if (!contactMgr) return senderId;
    @try {
        id contact = [contactMgr performSelector:@selector(getContactByName:) withObject:senderId];
        if (contact) {
            NSString *remark = [contact valueForKey:@"m_nsRemark"];
            if (remark.length) return remark;
            NSString *nick = [contact valueForKey:@"m_nsNickName"];
            if (nick.length) return nick;
            if ([contact respondsToSelector:@selector(getContactDisplayName)]) {
                NSString *dn = [contact performSelector:@selector(getContactDisplayName)];
                if (dn.length) return dn;
            }
        }
    } @catch (NSException *e) {}
    return senderId;
}

- (void)loadFromWeChatForSession:(NSString *)session limit:(NSInteger)limit completion:(void (^)(NSInteger count))completion {
    if (!session.length || limit <= 0) {
        if (completion) completion(0);
        return;
    }
    // WeChat 消息数据库访问放在主线程，避免后台线程访问宿主 DB/消息缓存引发崩溃
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self loadFromWeChatForSession:session limit:limit completion:completion];
        });
        return;
    }
    NSInteger added = 0;
    @try {
        id center = [objc_getClass("MMServiceCenter") defaultCenter];
        id msgMgr = [center performSelector:@selector(getService:) withObject:objc_getClass("CMessageMgr")];
        SEL sel = NSSelectorFromString(@"GetMsgByCreateTime:FromID:FromCreateTime:Limit:LeftCount:");
        if (msgMgr && [msgMgr respondsToSelector:sel]) {
            NSMethodSignature *sig = [msgMgr methodSignatureForSelector:sel];
            const char *retType = sig ? sig.methodReturnType : NULL;
            // 8.0.75/8.0.81 实测该 selector 的签名必须逐项校验：返回类型不是对象或参数数目不对时绝不调用，
            // 否则 NSInvocation getReturnValue 会越界写入栈内存（表现为 SIGSEGV addr 为垃圾值）。
            if (sig && sig.numberOfArguments == 7 && retType && retType[0] == '@' && sig.methodReturnLength <= (NSUInteger)sizeof(id)) {
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
                inv.selector = sel;
                NSString *s = session;
                unsigned long long fromID = 0;
                unsigned long long fromTime = 0;
                unsigned long long lim = (unsigned long long)limit;
                unsigned int leftCount = 0;
                [inv setArgument:&s atIndex:2];
                [inv setArgument:&fromID atIndex:3];
                [inv setArgument:&fromTime atIndex:4];
                [inv setArgument:&lim atIndex:5];
                [inv setArgument:&leftCount atIndex:6];
                [inv invokeWithTarget:msgMgr];
                id result = nil;
                [inv getReturnValue:&result];
                NSArray *wraps = [result isKindOfClass:[NSArray class]] ? (NSArray *)result : nil;
                WADiagLog(@"补拉历史: %@ 返回 %ld 条 (sig=%s)", session, (long)wraps.count, sig.methodReturnType ?: "?");
                for (id wrap in wraps) {
                    WAMessage *m = [self messageFromWrap:wrap session:session];
                    if (!m) continue;
                    NSString *key = [self keyForMessage:m];
                    BOOL exists = NO;
                    @synchronized (self) { exists = [self.seenKeys containsObject:key]; }
                    if (!exists) {
                        [self appendMessage:m];
                        added++;
                    }
                }
            } else {
                WADiagLog(@"补拉历史跳过: %@ 签名不匹配 (args=%lu ret=%s len=%lu)", session,
                          (unsigned long)(sig ? sig.numberOfArguments : 0), retType ?: "nil",
                          (unsigned long)(sig ? sig.methodReturnLength : 0));
            }
        }
    } @catch (NSException *e) {
        WADiagLog(@"补拉历史异常(已降级到插件缓存): %@", e.reason);
    }
    WA_LOG(@"会话 %@ 补拉历史 %ld 条", session, (long)added);
    if (completion) completion(added);
}

- (WAMessage *)messageFromWrap:(id)wrap session:(NSString *)session {
    if (!wrap) return nil;
    unsigned int type = [[wrap valueForKey:@"m_uiMessageType"] unsignedIntValue];
    if (type != 1) return nil;
    NSString *content = WAStringOrEmpty([wrap valueForKey:@"m_nsContent"]);
    if (!content.length) return nil;
    NSString *from = WAStringOrEmpty([wrap valueForKey:@"m_nsFromUsr"]);
    NSString *to = WAStringOrEmpty([wrap valueForKey:@"m_nsToUsr"]);
    WAMessage *m = [[WAMessage alloc] init];
    m.session = session;
    m.timestamp = [[wrap valueForKey:@"m_uiCreateTime"] doubleValue];
    m.svrID = [[wrap valueForKey:@"m_n64MesSvrID"] longLongValue];
    m.localID = [[wrap valueForKey:@"m_uiMesLocalID"] unsignedIntValue];
    m.messageType = type;

    NSString *selfId = [self selfWxid];
    BOOL isGroup = [session containsString:@"@chatroom"];
    NSString *sender = from;
    NSString *text = content;
    if (isGroup) {
        NSString *real = WAStringOrEmpty([wrap valueForKey:@"m_nsRealChatUsr"]);
        if (real.length && ![real containsString:@"@chatroom"]) {
            sender = real;
        } else {
            NSRange nl = [content rangeOfString:@"\n"];
            if (nl.location != NSNotFound && nl.location < 80) {
                NSString *prefix = [content substringToIndex:nl.location];
                if ([prefix rangeOfString:@":"].location != NSNotFound || [prefix hasPrefix:@"wxid_"]) {
                    sender = prefix;
                    text = [content substringFromIndex:nl.location + 1];
                }
            }
        }
    }
    m.senderId = sender;
    m.text = text;
    m.isSelf = [from isEqualToString:selfId] || (to.length && ![to isEqualToString:selfId] && [from isEqualToString:session]);
    m.senderName = m.isSelf ? @"我" : [self displayNameForSender:sender];
    return m;
}

- (NSString *)selfWxid {
    @try {
        id center = [objc_getClass("MMServiceCenter") defaultCenter];
        id contactMgr = [center performSelector:@selector(getService:) withObject:objc_getClass("CContactMgr")];
        id selfContact = [contactMgr performSelector:@selector(getSelfContact)];
        NSString *uid = [selfContact valueForKey:@"m_nsUsrName"];
        if (uid.length) return uid;
    } @catch (NSException *e) {}
    @try {
        id util = objc_getClass("SettingUtil");
        if ([util respondsToSelector:@selector(getLocalUsrName:)]) {
            NSString *uid = [util performSelector:@selector(getLocalUsrName:) withObject:@(0)];
            if (uid.length) return uid;
        }
    } @catch (NSException *e) {}
    return @"";
}

@end
