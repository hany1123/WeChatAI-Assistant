#import "WAMemory.h"
#import "WAConfig.h"
#import "WAHistory.h"
#import "WAAIClient.h"

static NSString *WAMemoryDirPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WeChatAI/memory"];
}

// 文件传输助手只是测试会话：里面的“用户发言”其实是测试输入，不能当风格样本/记忆来源，也不注入历史画像
static BOOL WAIsFileHelperSession(NSString *session) {
    return [session isKindOfClass:[NSString class]] && [[session lowercaseString] isEqualToString:@"filehelper"];
}

@interface WAMemory ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary *> *entries;
@property (nonatomic, strong) NSMutableSet<NSString *> *updating;
@end

@implementation WAMemory

+ (instancetype)shared {
    static WAMemory *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[WAMemory alloc] init]; });
    return inst;
}

- (instancetype)init {
    if (self = [super init]) {
        _entries = [NSMutableDictionary dictionary];
        _updating = [NSMutableSet set];
        [[NSFileManager defaultManager] createDirectoryAtPath:WAMemoryDirPath()
                                  withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return self;
}

- (NSString *)filePathForSession:(NSString *)session {
    return [WAMemoryDirPath() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%@.json", WAFileNameFromSession(session)]];
}

- (NSMutableDictionary *)entryForSession:(NSString *)session create:(BOOL)create {
    if (!session.length) return nil;
    @synchronized (self.entries) {
        NSMutableDictionary *e = self.entries[session];
        if (e || !create) return e;
        NSData *data = [NSData dataWithContentsOfFile:[self filePathForSession:session]];
        NSDictionary *dict = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        e = [dict isKindOfClass:[NSDictionary class]] ? [dict mutableCopy] : [NSMutableDictionary dictionary];
        self.entries[session] = e;
        return e;
    }
}

- (void)persistSession:(NSString *)session {
    NSDictionary *e = nil;
    @synchronized (self.entries) { e = [self.entries[session] copy]; }
    if (!e) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:e options:0 error:nil];
    if (data) [data writeToFile:[self filePathForSession:session] atomically:YES];
}

- (NSString *)memoryForSession:(NSString *)session {
    if (WAIsFileHelperSession(session)) return @"";
    NSString *s = nil;
    @synchronized (self.entries) { s = [self entryForSession:session create:NO][@"memory"]; }
    return [s isKindOfClass:[NSString class]] ? s : @"";
}

- (NSString *)styleForSession:(NSString *)session {
    if (WAIsFileHelperSession(session)) return @"";
    NSString *s = nil;
    @synchronized (self.entries) { s = [self entryForSession:session create:NO][@"style"]; }
    return [s isKindOfClass:[NSString class]] ? s : @"";
}

- (void)setMemory:(NSString *)text forSession:(NSString *)session {
    if (!session.length) return;
    @synchronized (self.entries) {
        NSMutableDictionary *e = [self entryForSession:session create:YES];
        e[@"memory"] = [text copy] ?: @"";
        e[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
    }
    [self persistSession:session];
}

- (void)setStyle:(NSString *)text forSession:(NSString *)session {
    if (!session.length) return;
    @synchronized (self.entries) {
        NSMutableDictionary *e = [self entryForSession:session create:YES];
        e[@"style"] = [text copy] ?: @"";
        e[@"styleAt"] = @([[NSDate date] timeIntervalSince1970]);
    }
    [self persistSession:session];
}

- (void)clearForSession:(NSString *)session {
    if (!session.length) return;
    @synchronized (self.entries) {
        [self.entries removeObjectForKey:session];
        [[NSFileManager defaultManager] removeItemAtPath:[self filePathForSession:session] error:nil];
    }
}

- (NSArray<NSString *> *)mySamplesForSession:(NSString *)session limit:(NSInteger)limit {
    if (WAIsFileHelperSession(session)) return @[];
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:400];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (WAMessage *m in hist) {
        if (!m.isSelf || m.isAI) continue;
        NSString *t = [m.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length < 1 || t.length > 80) continue;
        if ([seen containsObject:t]) continue;
        [seen addObject:t];
        [out addObject:t];
    }
    if (limit > 0 && out.count > (NSUInteger)limit) {
        return [out subarrayWithRange:NSMakeRange(out.count - (NSUInteger)limit, (NSUInteger)limit)];
    }
    return out;
}

- (NSString *)transcriptForSession:(NSString *)session limit:(NSInteger)limit {
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:limit];
    NSMutableString *t = [NSMutableString string];
    BOOL isGroup = [session containsString:@"@chatroom"];
    for (WAMessage *m in hist) {
        if (m.isSelf) {
            [t appendFormat:@"我：%@\n", m.text];
        } else if (isGroup && m.senderName.length) {
            [t appendFormat:@"%@：%@\n", m.senderName, m.text];
        } else {
            [t appendFormat:@"对方：%@\n", m.text];
        }
    }
    return t;
}

- (void)updateMemoryForSession:(NSString *)session force:(BOOL)force completion:(void (^)(NSString *))completion {
    if (!session.length || !WAConfig.shared.memoryEnabled || WAIsFileHelperSession(session)) {
        if (completion) completion(nil);
        return;
    }
    NSInteger turns = 0;
    @synchronized (self.entries) {
        NSMutableDictionary *e = [self entryForSession:session create:YES];
        turns = [e[@"turns"] integerValue] + 1;
        e[@"turns"] = @(turns);
    }
    if (!force && (turns % 3) != 0) {
        [self persistSession:session];
        if (completion) completion(nil);
        return;
    }
    @synchronized (self.updating) {
        if ([self.updating containsObject:session]) {
            if (completion) completion(nil);
            return;
        }
        [self.updating addObject:session];
    }
    NSString *old = [self memoryForSession:session];
    NSString *transcript = [self transcriptForSession:session limit:30];
    if (transcript.length < 4) {
        @synchronized (self.updating) { [self.updating removeObject:session]; }
        if (completion) completion(nil);
        return;
    }
    NSString *sys = @"你是聊天记忆整理助手。你会收到「已有记忆」和「最近聊天记录」，请更新对聊天对象（以及双方关系、近期约定、喜好、重要事实）的长期记忆。"
                     "要求：只保留仍有效的信息，合并重复，删除过期内容；用精简的中文要点（每条一行，不超过 8 条，总长 300 字内）；不要编造没有出现过的信息；不要记录密码、验证码、证件号等敏感隐私。只输出记忆正文。";
    NSString *usr = [NSString stringWithFormat:@"已有记忆：\n%@\n\n最近聊天记录：\n%@", old.length ? old : @"（暂无）", transcript];
    [[WAAIClient shared] completeWithSystemPrompt:sys userPrompt:usr maxTokens:480 completion:^(NSString *text, NSError *error) {
        @synchronized (self.updating) { [self.updating removeObject:session]; }
        if (!error && text.length) {
            NSString *trimmed = text.length > 600 ? [text substringToIndex:600] : text;
            [self setMemory:trimmed forSession:session];
            WADiagLog(@"记忆已更新: %@ (%lu 字)", session, (unsigned long)trimmed.length);
            if (completion) completion(trimmed);
        } else {
            if (error) WADiagLog(@"记忆更新失败: %@ | %@", session, error.localizedDescription);
            if (completion) completion(nil);
        }
    }];
}

- (void)learnStyleForSession:(NSString *)session completion:(void (^)(NSString *, NSInteger))completion {
    if (!session.length || WAIsFileHelperSession(session)) {
        if (completion) completion(nil, 0);
        return;
    }
    NSArray<NSString *> *samples = [self mySamplesForSession:session limit:60];
    if (samples.count < 5) {
        WADiagLog(@"风格学习跳过: %@ 样本不足(%lu 条)", session, (unsigned long)samples.count);
        if (completion) completion(nil, (NSInteger)samples.count);
        return;
    }
    NSString *joined = [samples componentsJoinedByString:@"\n"];
    NSString *sys = @"你是语言风格分析师。以下是用户本人在微信里真实发过的消息，请总结他的表达风格，供 AI 模仿他本人说话。"
                     "请用 200 字内的中文要点说明：整体语气、句子长短、常用语气词/口头禅、标点与表情习惯、情绪表达方式、称呼方式。只依据样本，不要编造。只输出画像正文。";
    NSString *usr = [NSString stringWithFormat:@"用户真实发言样本（共 %lu 条）：\n%@", (unsigned long)samples.count, joined];
    [[WAAIClient shared] completeWithSystemPrompt:sys userPrompt:usr maxTokens:400 completion:^(NSString *text, NSError *error) {
        if (!error && text.length) {
            NSString *trimmed = text.length > 500 ? [text substringToIndex:500] : text;
            [self setStyle:trimmed forSession:session];
            WADiagLog(@"风格学习完成: %@ 样本=%lu 字=%lu", session, (unsigned long)samples.count, (unsigned long)trimmed.length);
            if (completion) completion(trimmed, (NSInteger)samples.count);
        } else {
            if (error) WADiagLog(@"风格学习失败: %@ | %@", session, error.localizedDescription);
            if (completion) completion(nil, (NSInteger)samples.count);
        }
    }];
}

#pragma mark - 主动话题配额

- (NSString *)todayKey {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    return [df stringFromDate:[NSDate date]];
}

- (BOOL)consumeProactiveQuotaForSession:(NSString *)session maxPerDay:(NSInteger)maxPerDay {
    if (!session.length) return NO;
    NSString *today = [self todayKey];
    BOOL ok = NO;
    @synchronized (self.entries) {
        NSMutableDictionary *e = [self entryForSession:session create:YES];
        if (![e[@"proactiveDate"] isEqual:today]) {
            e[@"proactiveDate"] = today;
            e[@"proactiveCount"] = @(0);
        }
        NSInteger count = [e[@"proactiveCount"] integerValue];
        if (count < MAX(1, maxPerDay)) {
            e[@"proactiveCount"] = @(count + 1);
            e[@"lastProactiveAt"] = @([[NSDate date] timeIntervalSince1970]);
            ok = YES;
        }
    }
    if (ok) [self persistSession:session];
    return ok;
}

- (void)rollbackProactiveQuotaForSession:(NSString *)session {
    @synchronized (self.entries) {
        NSMutableDictionary *e = [self entryForSession:session create:NO];
        NSInteger count = [e[@"proactiveCount"] integerValue];
        if (e && count > 0) e[@"proactiveCount"] = @(count - 1);
    }
    [self persistSession:session];
}

@end
