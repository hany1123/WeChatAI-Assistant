#import "WAAIClient.h"
#import "WAConfig.h"
#import "WAHistory.h"

@implementation WAAIClient

+ (instancetype)shared {
    static WAAIClient *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        inst = [[WAAIClient alloc] init];
    });
    return inst;
}

- (NSString *)endpointURL {
    NSString *base = WAConfig.shared.baseURL.length ? WAConfig.shared.baseURL : @"https://api.deepseek.com/v1";
    base = [base stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while ([base hasSuffix:@"/"]) base = [base substringToIndex:base.length - 1];
    if ([base hasSuffix:@"/chat/completions"]) return base;
    return [base stringByAppendingString:@"/chat/completions"];
}

- (NSMutableArray<NSDictionary *> *)messagesForSession:(NSString *)session limit:(NSInteger)limit {
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:limit];
    NSMutableArray *arr = [NSMutableArray array];
    BOOL isGroup = [session containsString:@"@chatroom"];
    for (WAMessage *m in hist) {
        NSString *text = m.text.length ? m.text : @"";
        if (m.isSelf) {
            [arr addObject:@{@"role": @"assistant", @"content": text}];
        } else {
            NSString *label = isGroup && m.senderName.length ?
                [NSString stringWithFormat:@"%@: %@", m.senderName, text] : text;
            [arr addObject:@{@"role": @"user", @"content": label}];
        }
    }
    return arr;
}

- (void)postMessages:(NSArray<NSDictionary *> *)messages
          systemPrompt:(NSString *)systemPrompt
               maxTokens:(NSInteger)maxTokens
              completion:(void (^)(NSString *text, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.apiKey.length && [cfg.baseURL containsString:@"api."]) {
        if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:2 userInfo:
            @{NSLocalizedDescriptionKey: @"尚未填写 API Key，请在「插件 - WeChat AI 助手 - API Key」中填写"}]);
        return;
    }
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"model"] = cfg.model.length ? cfg.model : @"deepseek-chat";
    body[@"messages"] = messages;
    body[@"temperature"] = @(cfg.temperature);
    body[@"max_tokens"] = @(MAX(64, maxTokens));
    body[@"stream"] = @NO;

    NSData *json = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!json) {
        if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:3 userInfo:
            @{NSLocalizedDescriptionKey: @"请求体序列化失败"}]);
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[self endpointURL]]
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:MAX(10, cfg.timeout)];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (cfg.apiKey.length) {
        [req setValue:[NSString stringWithFormat:@"Bearer %@", cfg.apiKey] forHTTPHeaderField:@"Authorization"];
    }
    req.HTTPBody = json;

    NSURLSessionConfiguration *sconf = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    sconf.timeoutIntervalForRequest = MAX(10, cfg.timeout);
    sconf.timeoutIntervalForResource = MAX(15, cfg.timeout + 10);
    NSURLSession *session = [NSURLSession sessionWithConfiguration:sconf];

    NSURLSessionDataTask *task = [session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        [session finishTasksAndInvalidate];
        if (error) {
            WADiagLog(@"API 网络失败: %@ | %@", [self endpointURL], error.localizedDescription);
            WA_LOG(@"API 请求失败(第1次): %@", error.localizedDescription);
            if (completion) completion(nil, error);
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        NSInteger code = http ? http.statusCode : 0;
        NSString *respText = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        if (code < 200 || code >= 300) {
            WADiagLog(@"API HTTP %ld: %@", (long)code, [respText substringToIndex:MIN(respText.length, 240)]);
            WA_LOG(@"API HTTP %ld: %@", (long)code, [respText substringToIndex:MIN(respText.length, 400)]);
            if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:code userInfo:
                @{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"接口返回 HTTP %ld：%@", (long)code,
                    [respText substringToIndex:MIN(respText.length, 240)]]}]);
            return;
        }
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *choices = obj[@"choices"];
        NSDictionary *first = choices.firstObject;
        id msg = first[@"message"];
        NSString *content = [msg isKindOfClass:[NSDictionary class]] ? WAStringOrEmpty(msg[@"content"]) : WAStringOrEmpty(first[@"text"]);
        content = [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!content.length) {
            if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:4 userInfo:
                @{NSLocalizedDescriptionKey: @"模型返回内容为空"}]);
            return;
        }
        if (completion) completion(content, nil);
    }];
    [task resume];
}

- (void)testConnectionWithCompletion:(void (^)(BOOL ok, NSString *message))completion {
    NSDate *start = [NSDate date];
    NSArray *payload = @[
        @{@"role": @"system", @"content": @"你是一个连通性测试端点，只回复 OK。"},
        @{@"role": @"user", @"content": @"ping"}
    ];
    [self postMessages:payload systemPrompt:@"连通性测试" maxTokens:16 completion:^(NSString *text, NSError *error) {
        double elapsed = -[start timeIntervalSinceNow];
        if (error) {
            WADiagLog(@"连通测试失败（%.1fs）: %@", elapsed, error.localizedDescription);
            if (completion) completion(NO, [NSString stringWithFormat:@"连通失败（%.1fs）：%@", elapsed, error.localizedDescription]);
            return;
        }
        NSString *preview = text.length > 80 ? [text substringToIndex:80] : text;
        WADiagLog(@"连通测试成功（%.1fs）模型=%@ 地址=%@", elapsed, WAConfig.shared.model, [self endpointURL]);
        if (completion) completion(YES, [NSString stringWithFormat:@"连通成功（%.1fs）\n模型：%@\n地址：%@\n返回：%@",
                                         elapsed, WAConfig.shared.model, [self endpointURL], preview]);
    }];
}

- (void)chatForSession:(NSString *)session
             onMessage:(WAMessage *)trigger
            completion:(void (^)(NSString *reply, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSInteger limit = MAX(4, cfg.historyMaxMessages);
    NSMutableArray *messages = [self messagesForSession:session limit:limit];
    // 确保触发消息一定在末尾（历史缓冲可能尚未落盘该条）
    if (trigger && trigger.text.length) {
        NSString *last = [messages.lastObject isKindOfClass:[NSDictionary class]] ? WAStringOrEmpty(messages.lastObject[@"content"]) : @"";
        NSString *expected = trigger.isSelf ? trigger.text :
            ([session containsString:@"@chatroom"] && trigger.senderName.length ?
                [NSString stringWithFormat:@"%@: %@", trigger.senderName, trigger.text] : trigger.text);
        if (![last isEqualToString:expected]) {
            [messages addObject:@{@"role": trigger.isSelf ? @"assistant" : @"user", @"content": expected}];
        }
    }
    NSString *sys = [cfg systemPromptForSession:session];
    if ([session containsString:@"@chatroom"]) {
        sys = [sys stringByAppendingString:@"\n当前为微信群聊，历史内容中的「昵称: 内容」表示对应成员发言，请结合多位成员的历史对话理解语境。"];
    }
    NSMutableArray *payload = [NSMutableArray arrayWithObject:@{@"role": @"system", @"content": sys}];
    [payload addObjectsFromArray:messages];
    WA_LOG(@"会话 %@ 发送 %lu 条上下文", session, (unsigned long)(payload.count - 1));
    [self postMessages:payload systemPrompt:sys maxTokens:cfg.maxTokens completion:completion];
}

- (void)summarizeSession:(NSString *)session
                   count:(NSInteger)count
              completion:(void (^)(NSString *summary, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSInteger need = count > 0 ? count : cfg.summaryMessageCount;
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:need];
    if (hist.count < MIN(5, need) && cfg.loadHistoryFromWeChat) {
        [WAHistory.shared loadFromWeChatForSession:session limit:need completion:^(NSInteger added) {
            [self buildSummaryRequest:session count:need completion:completion];
        }];
    } else {
        [self buildSummaryRequest:session count:need completion:completion];
    }
}

- (void)buildSummaryRequest:(NSString *)session count:(NSInteger)need completion:(void (^)(NSString *, NSError *))completion {
    WAConfig *cfg = WAConfig.shared;
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:need];
    if (!hist.count) {
        if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:5 userInfo:
            @{NSLocalizedDescriptionKey: @"当前会话暂无可总结的聊天记录"}]);
        return;
    }
    NSMutableString *transcript = [NSMutableString string];
    for (WAMessage *m in hist) {
        NSString *who = m.isSelf ? @"我" : (m.senderName.length ? m.senderName : @"成员");
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"MM-dd HH:mm";
        NSString *ts = m.timestamp > 0 ? [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:m.timestamp]] : @"";
        [transcript appendFormat:@"[%@] %@: %@\n", ts, who, m.text];
    }
    NSMutableArray *payload = [NSMutableArray array];
    [payload addObject:@{@"role": @"system", @"content": cfg.summarySystemPrompt}];
    [payload addObject:@{@"role": @"user", @"content": [NSString stringWithFormat:@"以下是聊天记录（共 %lu 条）：\n%@", (unsigned long)hist.count, transcript]}];
    [self postMessages:payload systemPrompt:cfg.summarySystemPrompt maxTokens:MAX(600, cfg.maxTokens) completion:completion];
}

@end
