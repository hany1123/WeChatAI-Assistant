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
        @"messageType": @(self.messageType),
        @"imagePath": self.imagePath ?: @"",
        @"videoPath": self.videoPath ?: @""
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
    NSString *ip = d[@"imagePath"];
    m.imagePath = [ip isKindOfClass:[NSString class]] ? ip : @"";
    NSString *vp = d[@"videoPath"];
    m.videoPath = [vp isKindOfClass:[NSString class]] ? vp : @"";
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
    // 8.0.75 真机验证：从插件里调用宿主 CMessageMgr -GetMsgByCreateTime:FromID:FromCreateTime:Limit:LeftCount:
    // 会在宿主内部 SIGBUS/SIGSEGV（地址如 0x1e00000000），与线程无关（主线程调用同样崩）。
    // 为保证“收到消息绝不闪退”，这里直接停用该接口，历史只使用插件自身持久化的记录。
    WADiagLog(@"补拉本机历史已禁用: %@（宿主接口在 8.0.75 上调用会崩溃）", session);
    if (completion) completion(0);
}

- (WAMessage *)messageFromWrap:(id)wrap session:(NSString *)session {
    if (!wrap) return nil;
    unsigned int type = [[wrap valueForKey:@"m_uiMessageType"] unsignedIntValue];
    // 1=文本，3=图片，43=视频，47=表情（表情包）；其余类型（语音/系统消息等）暂不处理
    if (type != 1 && type != 3 && type != 43 && type != 47) return nil;
    NSString *content = WAStringOrEmpty([wrap valueForKey:@"m_nsContent"]);
    if (type == 3) content = @"[图片]";
    if (type == 43) content = @"[视频]";
    if (type == 47) content = @"[表情]";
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
    if (type == 3) m.imagePath = [self imagePathFromWrap:wrap];
    if (type == 43) {
        m.videoPath = [self videoPathFromWrap:wrap];
        m.imagePath = [self imagePathFromWrap:wrap];   // 视频封面/缩略图（可能为 nil）
    }
    return m;
}

// 从 CMessageWrap 解析视频本地路径：MMImgDataItem_Message.videoPath 优先，其次宿主 CMessageWrap 的视频路径方法
- (NSString *)realVideoPathFromWrap:(id)wrap {
    if (!wrap) return nil;
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    @try {
        Class itemCls = objc_getClass("MMImgDataItem_Message");
        if (itemCls) {
            SEL initSel = sel_registerName("initWithMsgWrap:");
            if ([itemCls instancesRespondToSelector:initSel]) {
                id item = ((id (*)(id, SEL, id))objc_msgSend)([(id)itemCls alloc], initSel, wrap);
                if (item) {
                    const char *names[] = {"rawVideoPath", "videoPath"};
                    for (int i = 0; i < 2; i++) {
                        SEL s = sel_registerName(names[i]);
                        if ([item respondsToSelector:s]) {
                            id v = ((id (*)(id, SEL))objc_msgSend)(item, s);
                            if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) [cands addObject:(NSString *)v];
                        }
                    }
                }
            }
        }
    } @catch (NSException *e) {
        WADiagLog(@"视频路径解析(MMImgDataItem_Message)异常: %@", e.reason);
    }
    const char *wrapSels[] = {"getFormatVideoPath", "getTempVideoPath", "getRawFormatPath", "msgFilePath"};
    for (int i = 0; i < 4; i++) {
        @try {
            SEL s = sel_registerName(wrapSels[i]);
            if ([wrap respondsToSelector:s]) {
                id v = ((id (*)(id, SEL))objc_msgSend)(wrap, s);
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) [cands addObject:(NSString *)v];
            }
        } @catch (NSException *e) {}
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in cands) {
        if (![p isKindOfClass:[NSString class]] || !p.length) continue;
        if ([fm fileExistsAtPath:p]) {
            NSDictionary *attr = [fm attributesOfItemAtPath:p error:nil];
            if ([[attr objectForKey:NSFileSize] longLongValue] > 1000) return p;
        }
    }
    if (cands.count) WADiagLog(@"视频文件不存在: %@", cands.firstObject);
    return nil;
}

- (NSString *)videoPathFromWrap:(id)wrap {
    return [self realVideoPathFromWrap:wrap];
}

// 收集图片消息的候选本地路径（MMImgDataItem_Message 的 *Path 优先，其次 CMessageWrap 的路径方法）
- (NSMutableArray<NSString *> *)imageCandidatePathsFromWrap:(id)wrap item:(id *)outItem {
    NSMutableArray<NSString *> *cands = [NSMutableArray array];
    @try {
        Class itemCls = objc_getClass("MMImgDataItem_Message");
        if (itemCls) {
            SEL initSel = sel_registerName("initWithMsgWrap:");
            if ([itemCls instancesRespondToSelector:initSel]) {
                id item = ((id (*)(id, SEL, id))objc_msgSend)([(id)itemCls alloc], initSel, wrap);
                if (outItem) *outItem = item;
                if (item) {
                    const char *names[] = {"hdImagePath", "imagePath", "videoThumbImagePath", "thumbImagePath", "originImagePath", "bigImagePath", "middleImagePath"};
                    for (int i = 0; i < 7; i++) {
                        SEL s = sel_registerName(names[i]);
                        if ([item respondsToSelector:s]) {
                            @try {
                                id v = ((id (*)(id, SEL))objc_msgSend)(item, s);
                                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) [cands addObject:(NSString *)v];
                            } @catch (NSException *e) {}
                        }
                    }
                }
            }
        }
    } @catch (NSException *e) {
        WADiagLog(@"图片路径解析(MMImgDataItem_Message)异常: %@", e.reason);
    }
    const char *wrapSels[] = {"getHDThumbImagePath", "getThumbImagePath", "getHDImagePath", "getImagePath", "getOriginImagePath", "msgFilePath"};
    for (int i = 0; i < 6; i++) {
        @try {
            SEL s = sel_registerName(wrapSels[i]);
            if ([wrap respondsToSelector:s]) {
                id v = ((id (*)(id, SEL))objc_msgSend)(wrap, s);
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) [cands addObject:(NSString *)v];
            }
        } @catch (NSException *e) {}
    }
    @try {
        id v = [wrap valueForKey:@"m_nsImgPath"];
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) [cands addObject:(NSString *)v];
    } @catch (NSException *e) {}
    return cands;
}

- (BOOL)isUsableImageFile:(NSString *)path minSize:(long long)minSize {
    if (!path.length) return NO;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if (!attr) return NO;
    if ([[attr objectForKey:NSFileType] isEqual:NSFileTypeDirectory]) return NO;
    long long sz = [[attr objectForKey:NSFileSize] longLongValue];
    if (sz < minSize) return NO;
    NSData *d = [NSData dataWithContentsOfFile:path options:0 error:nil];
    return d.length > 0 && [UIImage imageWithData:d] != nil;
}

// 只查找真实图片文件（不含缩略图缓存），找不到返回 nil
- (NSString *)realImagePathFromWrap:(id)wrap {
    if (!wrap) return nil;
    NSMutableArray<NSString *> *cands = [self imageCandidatePathsFromWrap:wrap item:NULL];
    NSFileManager *fm = [NSFileManager defaultManager];
    // 1) 候选路径直接存在且可解码
    for (NSString *p in cands) {
        if ([self isUsableImageFile:p minSize:100]) return p;
    }
    // 2) 同目录同名主名兄弟文件（2432.pic_hd 实际可能是 2432.pic / 2432.jpg / 2432.pic_t）
    for (NSString *p in cands) {
        NSString *dir = [p stringByDeletingLastPathComponent];
        NSString *base = [[p lastPathComponent] stringByDeletingPathExtension];
        if (!base.length) continue;
        NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:dir error:nil];
        NSString *best = nil;
        long long bestSize = 0;
        for (NSString *f in files) {
            if (![[[f lastPathComponent] stringByDeletingPathExtension] isEqualToString:base]) continue;
            NSString *full = [dir stringByAppendingPathComponent:f];
            NSDictionary *attr = [fm attributesOfItemAtPath:full error:nil];
            if ([[attr objectForKey:NSFileType] isEqual:NSFileTypeDirectory]) continue;
            long long sz = [[attr objectForKey:NSFileSize] longLongValue];
            if (sz > bestSize && [self isUsableImageFile:full minSize:100]) { bestSize = sz; best = full; }
        }
        if (best.length) {
            WADiagLog(@"图片路径换用同目录文件: %@", best.lastPathComponent);
            return best;
        }
    }
    // 3) 扫描同一 ImgV2 根目录下其它哈希子目录（发送者/会话目录可能与记录路径不一致）
    for (NSString *p in cands) {
        NSRange r = [p rangeOfString:@"/ImgV2/"];
        if (r.location == NSNotFound) continue;
        NSString *root = [[p substringToIndex:r.location] stringByAppendingPathComponent:@"ImgV2"];
        NSString *base = [[p lastPathComponent] stringByDeletingPathExtension];
        if (!base.length) continue;
        NSArray<NSString *> *subs = [fm contentsOfDirectoryAtPath:root error:nil];
        NSString *best = nil;
        long long bestSize = 0;
        int scanned = 0;
        for (NSString *sub in subs) {
            if (scanned > 80) break;
            NSString *sd = [root stringByAppendingPathComponent:sub];
            BOOL isDir = NO;
            if (![fm fileExistsAtPath:sd isDirectory:&isDir] || !isDir) continue;
            scanned++;
            NSArray<NSString *> *files = [fm contentsOfDirectoryAtPath:sd error:nil];
            for (NSString *f in files) {
                if (![[[f lastPathComponent] stringByDeletingPathExtension] isEqualToString:base]) continue;
                NSString *full = [sd stringByAppendingPathComponent:f];
                NSDictionary *attr = [fm attributesOfItemAtPath:full error:nil];
                if ([[attr objectForKey:NSFileType] isEqual:NSFileTypeDirectory]) continue;
                long long sz = [[attr objectForKey:NSFileSize] longLongValue];
                if (sz > bestSize && [self isUsableImageFile:full minSize:100]) { bestSize = sz; best = full; }
            }
        }
        if (best.length) {
            WADiagLog(@"图片路径在 ImgV2 其它目录找到: %@ (%@)", best.lastPathComponent, best.stringByDeletingLastPathComponent.lastPathComponent);
            return best;
        }
    }
    return nil;
}

// 从 CMessageWrap 解析图片本地路径：真实文件（候选路径/同目录兄弟/ImgV2 其它目录）优先，
// 都找不到时用 MMImgDataItem 的 UIImage 或消息缩略图数据写缓存文件兜底。
- (NSString *)imagePathFromWrap:(id)wrap {
    if (!wrap) return nil;
    NSString *real = [self realImagePathFromWrap:wrap];
    if (real.length) return real;
    id item = nil;
    NSMutableArray<NSString *> *cands = [self imageCandidatePathsFromWrap:wrap item:&item];
    UIImage *fallbackImage = nil;
    if (item) {
        const char *imgNames[] = {"image", "hdImage", "thumbImage", "videoThumbImage"};
        for (int i = 0; i < 4; i++) {
            SEL s = sel_registerName(imgNames[i]);
            if ([item respondsToSelector:s]) {
                @try {
                    id v = ((id (*)(id, SEL))objc_msgSend)(item, s);
                    if ([v isKindOfClass:[UIImage class]] && ((UIImage *)v).size.width > 1) { fallbackImage = (UIImage *)v; break; }
                } @catch (NSException *e) {}
            }
        }
    }
    NSData *thumbData = nil;
    @try {
        id d = [wrap valueForKey:@"m_dtThumbnail"];
        if ([d isKindOfClass:[NSData class]] && [(NSData *)d length] > 100) thumbData = (NSData *)d;
    } @catch (NSException *e) {}
    NSData *outData = nil;
    UIImage *decoded = nil;
    NSString *source = nil;
    if (fallbackImage) {
        outData = UIImageJPEGRepresentation(fallbackImage, 0.85);
        decoded = fallbackImage;
        source = @"MMImgDataItem.image";
    }
    if (!outData.length && thumbData.length) {
        UIImage *img = [UIImage imageWithData:thumbData];
        if (img && img.size.width > 1) {
            decoded = img;
            outData = UIImageJPEGRepresentation(img, 0.85);
            source = @"m_dtThumbnail";
        } else {
            const unsigned char *b = (const unsigned char *)thumbData.bytes;
            WADiagLog(@"缩略图数据无法解码: %lu 字节 头部=%02x%02x%02x%02x",
                      (unsigned long)thumbData.length, b[0], b[1], b[2], b[3]);
        }
    }
    if (outData.length > 100) {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WeChatAI/cacheimg"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *fp = [dir stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"img_%.0f_%u.jpg", [[NSDate date] timeIntervalSince1970], (unsigned)(time(NULL) % 100000)]];
        if ([outData writeToFile:fp atomically:YES]) {
            WADiagLog(@"图片缓存: %@ (%lu KB, %ldx%ld, 来源=%@)", fp.lastPathComponent,
                      (unsigned long)(outData.length / 1024), (long)decoded.size.width, (long)decoded.size.height, source ?: @"?");
            return fp;
        }
    }
    if (cands.count) WADiagLog(@"图片文件不存在: %@", cands.firstObject);
    return nil;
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
