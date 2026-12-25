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
        NSArray *arr = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![arr isKindOfClass:[NSArray class]] || arr.count == 0) continue;
        NSMutableArray *msgs = [NSMutableArray array];
        for (id x in arr) {
            WAMessage *m = [WAMessage fromDict:x];
            if (m && m.text.length) [msgs addObject:m];
        }
        NSString *key = [[f stringByDeletingPathExtension] copy];
        if (msgs.count) {
            self.buffers[key] = msgs;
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
    NSMutableArray *arr = self.buffers[session];
    if (!arr) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:arr options:0 error:nil];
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
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSInteger added = 0;
        @try {
            id center = [objc_getClass("MMServiceCenter") defaultCenter];
            id msgMgr = [center performSelector:@selector(getService:) withObject:objc_getClass("CMessageMgr")];
            SEL sel = @selector(GetMsgByCreateTime:FromID:FromCreateTime:Limit:LeftCount:);
            if (msgMgr && [msgMgr respondsToSelector:sel]) {
                unsigned int leftCount = 0;
                NSArray *wraps = nil;
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:[msgMgr methodSignatureForSelector:sel]];
                inv.selector = sel;
                NSString *s = session;
                unsigned int fromID = 0;
                unsigned int fromTime = 0;
                unsigned int lim = (unsigned int)limit;
                [inv setArgument:&s atIndex:2];
                [inv setArgument:&fromID atIndex:3];
                [inv setArgument:&fromTime atIndex:4];
                [inv setArgument:&lim atIndex:5];
                [inv setArgument:&leftCount atIndex:6];
                [inv invokeWithTarget:msgMgr];
                __unsafe_unretained id result = nil;
                [inv getReturnValue:&result];
                wraps = [result isKindOfClass:[NSArray class]] ? result : nil;
                for (id wrap in wraps) {
                    WAMessage *m = [self messageFromWrap:wrap session:session];
                    if (m) {
                        NSInteger before = self.seenKeys.count;
                        [self appendMessage:m];
                        if (self.seenKeys.count > before) added++;
                    }
                }
            }
        } @catch (NSException *e) {
            WA_LOG(@"补拉本机历史失败(已降级到插件缓存): %@", e.reason);
        }
        WA_LOG(@"会话 %@ 补拉历史 %ld 条", session, (long)added);
        if (completion) completion(added);
    });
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
