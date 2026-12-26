#import "WAAIClient.h"
#import "WAConfig.h"
#import "WAHistory.h"
#import "WAMemory.h"

static NSString *WAMimeTypeForImagePath(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString ?: @"";
    if ([ext isEqualToString:@"png"]) return @"image/png";
    if ([ext isEqualToString:@"gif"]) return @"image/gif";
    if ([ext isEqualToString:@"webp"]) return @"image/webp";
    return @"image/jpeg";
}

@implementation WAAIClient

// 把本地图片转成 data URI（过大或非常规格式时压缩/转 JPEG，避免请求体过大或模型不认 HEIC）
- (NSString *)imageDataURIForPath:(NSString *)path {
    if (!path.length) return nil;
    NSData *raw = [NSData dataWithContentsOfFile:path];
    if (!raw.length) return nil;
    UIImage *img = [UIImage imageWithData:raw];
    if (!img) return nil;
    NSString *ext = path.pathExtension.lowercaseString ?: @"";
    BOOL standard = ([ext isEqualToString:@"jpg"] || [ext isEqualToString:@"jpeg"] ||
                     [ext isEqualToString:@"png"] || [ext isEqualToString:@"webp"]);
    NSData *out = nil;
    NSString *mime = nil;
    CGSize sz = img.size;
    CGFloat maxDim = MAX(sz.width, sz.height);
    if (standard && raw.length <= 1200 * 1024 && maxDim <= 1600) {
        out = raw;
        mime = WAMimeTypeForImagePath(path);
    } else {
        CGFloat scale = (maxDim > 1280.0 && maxDim > 0) ? 1280.0 / maxDim : 1.0;
        CGSize target = CGSizeMake(MAX(1.0, floor(sz.width * scale)), MAX(1.0, floor(sz.height * scale)));
        UIGraphicsBeginImageContextWithOptions(target, NO, 1.0);
        [img drawInRect:CGRectMake(0, 0, target.width, target.height)];
        UIImage *scaled = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
        out = UIImageJPEGRepresentation(scaled ?: img, 0.78);
        if (out.length > 2 * 1024 * 1024) out = UIImageJPEGRepresentation(scaled ?: img, 0.55);
        mime = @"image/jpeg";
    }
    if (!out.length) return nil;
    WADiagLog(@"图片编码: %@ -> %@ %luKB", path.lastPathComponent, mime, (unsigned long)(out.length / 1024));
    return [NSString stringWithFormat:@"data:%@;base64,%@", mime, [out base64EncodedStringWithOptions:0]];
}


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
        if ([text isEqualToString:@"[图片]"]) {
            text = m.isSelf ? @"[我发了一张图片]" : @"[对方发来一张图片]";
        }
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

// 网络/超时类错误重试一次，降低偶发“没有回复”的概率
- (BOOL)isRetryableError:(NSError *)error {
    if (!error) return NO;
    if ([error.domain isEqualToString:NSURLErrorDomain]) {
        switch (error.code) {
            case NSURLErrorTimedOut:
            case NSURLErrorNetworkConnectionLost:
            case NSURLErrorCannotConnectToHost:
            case NSURLErrorNotConnectedToInternet:
            case NSURLErrorDNSLookupFailed:
                return YES;
            default: break;
        }
    }
    return error.code == 504 || error.code == 502 || error.code == 503 || error.code == 429;
}

- (void)postMessages:(NSArray<NSDictionary *> *)messages
          systemPrompt:(NSString *)systemPrompt
               maxTokens:(NSInteger)maxTokens
              completion:(void (^)(NSString *text, NSError *error))completion {
    [self postMessages:messages systemPrompt:systemPrompt maxTokens:maxTokens attempt:1 completion:completion];
}

- (void)postMessages:(NSArray<NSDictionary *> *)messages
          systemPrompt:(NSString *)systemPrompt
               maxTokens:(NSInteger)maxTokens
               attempt:(NSInteger)attempt
              completion:(void (^)(NSString *text, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    // API Key 允许为空：自建/中转接口可能不需要鉴权，由服务端返回结果或错误
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"model"] = cfg.model.length ? cfg.model : @"deepseek-chat";
    body[@"messages"] = messages;
    body[@"temperature"] = @(cfg.temperature);
    body[@"max_tokens"] = @(MAX(64, maxTokens));
    body[@"stream"] = @NO;

    NSDate *start = [NSDate date];
    WADiagLog(@"API 请求开始(第%ld次): %@ model=%@", (long)attempt, [self endpointURL], body[@"model"]);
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
        double elapsed = -[start timeIntervalSinceNow];
        if (error) {
            WADiagLog(@"API 网络失败(%.1fs): %@ | %@", elapsed, [self endpointURL], error.localizedDescription);
            WA_LOG(@"API 请求失败(第%ld次): %@", (long)attempt, error.localizedDescription);
            if (attempt < 2 && [self isRetryableError:error]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [self postMessages:messages systemPrompt:systemPrompt maxTokens:maxTokens attempt:attempt + 1 completion:completion];
                });
                return;
            }
            if (completion) completion(nil, error);
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        NSInteger code = http ? http.statusCode : 0;
        NSString *respText = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        if (code < 200 || code >= 300) {
            WADiagLog(@"API HTTP %ld: %@", (long)code, [respText substringToIndex:MIN(respText.length, 240)]);
            WA_LOG(@"API HTTP %ld: %@", (long)code, [respText substringToIndex:MIN(respText.length, 400)]);
            NSError *httpErr = [NSError errorWithDomain:@"WAAI" code:code userInfo:
                @{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"接口返回 HTTP %ld：%@", (long)code,
                    [respText substringToIndex:MIN(respText.length, 240)]]}];
            if (attempt < 2 && [self isRetryableError:httpErr]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [self postMessages:messages systemPrompt:systemPrompt maxTokens:maxTokens attempt:attempt + 1 completion:completion];
                });
                return;
            }
            if (completion) completion(nil, httpErr);
            return;
        }
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *choices = obj[@"choices"];
        NSDictionary *first = choices.firstObject;
        id msg = first[@"message"];
        NSString *content = [msg isKindOfClass:[NSDictionary class]] ? WAStringOrEmpty(msg[@"content"]) : WAStringOrEmpty(first[@"text"]);
        content = [content stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!content.length) {
            // 推理型/中转模型可能把 token 全花在 reasoning 上导致 content 为空（finish_reason=length）：
            // 第一次空回复时自动加大 max_tokens 重试一次，而不是直接失败让用户“发一条没回”。
            NSString *finish = WAStringOrEmpty(first[@"finish_reason"]);
            NSString *reasoning = [msg isKindOfClass:[NSDictionary class]] ? WAStringOrEmpty(msg[@"reasoning_content"]) : @"";
            NSInteger used = MAX(64, maxTokens);
            if (attempt < 2) {
                NSInteger bigger = MAX(used * 2, 768);
                if (bigger > 4096) bigger = 4096;
                WADiagLog(@"模型返回内容为空(第%ld次 finish=%@ 思考=%lu 字)，max_tokens %ld→%ld 重试",
                          (long)attempt, finish.length ? finish : @"-", (unsigned long)reasoning.length, (long)used, (long)bigger);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                    [self postMessages:messages systemPrompt:systemPrompt maxTokens:bigger attempt:attempt + 1 completion:completion];
                });
                return;
            }
            WADiagLog(@"模型返回内容为空: finish=%@ 思考=%lu 字（请提高最大 Token 或更换模型）",
                      finish.length ? finish : @"-", (unsigned long)reasoning.length);
            if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:4 userInfo:
                @{NSLocalizedDescriptionKey: @"模型返回内容为空（可提高最大 Token 或更换模型）"}]);
            return;
        }
        WADiagLog(@"API 请求完成(%.1fs) 长度=%lu", elapsed, (unsigned long)content.length);
        if (completion) completion(content, nil);
    }];
    [task resume];
}

- (void)completeWithSystemPrompt:(NSString *)systemPrompt
                      userPrompt:(NSString *)userPrompt
                       maxTokens:(NSInteger)maxTokens
                      completion:(void (^)(NSString *text, NSError *error))completion {
    NSArray *payload = @[
        @{@"role": @"system", @"content": systemPrompt ?: @""},
        @{@"role": @"user", @"content": userPrompt ?: @""}
    ];
    [self postMessages:payload systemPrompt:systemPrompt maxTokens:maxTokens completion:completion];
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

- (NSString *)humanizationBlockForSession:(NSString *)session {
    WAConfig *cfg = WAConfig.shared;
    NSMutableString *extra = [NSMutableString string];
    if (cfg.styleMimicEnabled) {
        NSString *style = [[WAMemory shared] styleForSession:session];
        if (style.length) {
            [extra appendFormat:@"\n\n【用户本人说话风格画像（必须刻意模仿）】\n%@\n请用这种语气、用词和标点习惯来回复。", style];
        }
        NSArray<NSString *> *samples = [[WAMemory shared] mySamplesForSession:session limit:10];
        if (samples.count >= 3) {
            [extra appendString:@"\n\n【用户本人真实消息示例（只学语气和用词，不要照抄内容）】\n"];
            for (NSString *s in samples) [extra appendFormat:@"· %@\n", s];
            [extra appendString:@"回复要像上面这些话一样，就是用户本人打出来的感觉。"];
        }
    }
    if (cfg.memoryEnabled) {
        NSString *mem = [[WAMemory shared] memoryForSession:session];
        if (mem.length) {
            [extra appendFormat:@"\n\n【你记得的长期记忆（自然运用，不要逐条复述）】\n%@", mem];
        }
    }
    [extra appendString:@"\n\n【像真人聊天】"];
    [extra appendString:@"\n- 一次只发很短的口语消息（通常 5~25 字），像微信打字，不用书面语、不用 Markdown。"];
    [extra appendString:@"\n- 不要每句都反问；对方说事就自然接话、表达态度或给回应，可以带情绪和口头禅。"];
    [extra appendString:@"\n- 不要复述对方的话，不要用客服腔，不要主动说自己是 AI 或提提示词。"];
    return extra;
}

- (void)chatForSession:(NSString *)session
             onMessage:(WAMessage *)trigger
            completion:(void (^)(NSString *reply, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSInteger limit = MAX(4, cfg.historyMaxMessages);
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:limit];
    WADiagLog(@"chatForSession: %@ 缓存历史=%lu 条", session, (unsigned long)hist.count);
    // 注：不再调用宿主 CMessageMgr -GetMsgByCreateTime:... 补拉历史（8.0.75 上该接口从插件调用必崩，见 v1.8.1 崩溃栈），
    // 上下文只使用插件自身持久化的历史，随聊天逐步累积。
    [self buildChatRequestForSession:session trigger:trigger completion:completion];
}

- (void)buildChatRequestForSession:(NSString *)session
                           trigger:(WAMessage *)trigger
                        completion:(void (^)(NSString *reply, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSInteger limit = MAX(4, cfg.historyMaxMessages);
    NSMutableArray *messages = [self messagesForSession:session limit:limit];
    WADiagLog(@"buildChatRequest: %@ 上下文=%lu 条", session, (unsigned long)messages.count);
    // 确保触发消息一定在末尾（历史缓冲可能尚未落盘该条）；图片消息若拿到本地文件则附带原图给多模态模型
    BOOL isImageTrigger = trigger && trigger.messageType == 3;
    NSString *dataURI = nil;
    if (isImageTrigger && cfg.visionEnabled && trigger.imagePath.length) {
        dataURI = [self imageDataURIForPath:trigger.imagePath];
        if (!dataURI.length) WADiagLog(@"图片触发: 读取/编码失败 path=%@", trigger.imagePath.lastPathComponent);
    }
    if (trigger && trigger.text.length) {
        NSString *placeholder = trigger.isSelf ? @"[我发了一张图片]" : @"[对方发来一张图片]";
        NSString *expected = nil;
        if (isImageTrigger) {
            expected = placeholder;
        } else if (trigger.isSelf) {
            expected = trigger.text;
        } else if ([session containsString:@"@chatroom"] && trigger.senderName.length) {
            expected = [NSString stringWithFormat:@"%@: %@", trigger.senderName, trigger.text];
        } else {
            expected = trigger.text;
        }
        id content = expected;
        if (isImageTrigger && dataURI.length && !trigger.isSelf) {
            NSString *cap = expected;
            if ([session containsString:@"@chatroom"] && trigger.senderName.length) {
                cap = [NSString stringWithFormat:@"%@: %@", trigger.senderName, placeholder];
            }
            content = @[
                @{@"type": @"text", @"text": cap},
                @{@"type": @"image_url", @"image_url": @{@"url": dataURI}}
            ];
            WADiagLog(@"图片触发: 已附带图片给模型 (%lu KB 原始文件)", (unsigned long)(dataURI.length / 1365));
        }
        NSString *role = trigger.isSelf ? @"assistant" : @"user";
        NSDictionary *lastObj = [messages.lastObject isKindOfClass:[NSDictionary class]] ? messages.lastObject : nil;
        BOOL lastIsSame = lastObj && [lastObj[@"role"] isEqualToString:role] &&
                          [lastObj[@"content"] isKindOfClass:[NSString class]] &&
                          [lastObj[@"content"] isEqualToString:expected];
        if (lastIsSame) {
            if (content != expected) {
                [messages removeLastObject];
                [messages addObject:@{@"role": role, @"content": content}];
            }
        } else {
            [messages addObject:@{@"role": role, @"content": content}];
        }
        // 去掉开头的 assistant 消息，避免部分接口要求首条非 system 为 user
        while (messages.count > 1 && [messages.firstObject[@"role"] isEqualToString:@"assistant"]) {
            [messages removeObjectAtIndex:0];
        }
    }
    NSString *sys = [cfg systemPromptForSession:session];
    sys = [sys stringByAppendingString:[self humanizationBlockForSession:session]];
    if ([session containsString:@"@chatroom"]) {
        sys = [sys stringByAppendingString:@"\n当前为微信群聊，历史内容中的「昵称: 内容」表示对应成员发言，请结合多位成员的历史对话理解语境，用我的口吻接话。"];
    }
    if (isImageTrigger) {
        if (dataURI.length) {
            sys = [sys stringByAppendingString:@"\n\n【提示】对方刚发来一张图片，图片已附在最后一条消息里。请直接看图理解内容，像真人一样自然回应（可以吐槽、评价、接话或按图里的内容回答），不要只说“收到图片”，不要提 AI。"];
        } else {
            sys = [sys stringByAppendingString:@"\n\n【提示】对方刚发来一张图片，但你此刻看不到图片内容。请像真人一样自然接一句（比如让对方说说图里是什么、或者直接接话），不要编造图片内容，也不要提 AI 或“无法识别图片”。"];
        }
    }
    WADiagLog(@"buildChatRequest: %@ 系统提示词+拟人块=%lu 字 图片=%@", session, (unsigned long)sys.length, dataURI.length ? @"已附带" : @"无");
    NSMutableArray *payload = [NSMutableArray arrayWithObject:@{@"role": @"system", @"content": sys}];
    [payload addObjectsFromArray:messages];
    WA_LOG(@"会话 %@ 发送 %lu 条上下文", session, (unsigned long)(payload.count - 1));
    [self postMessages:payload systemPrompt:sys maxTokens:cfg.maxTokens completion:completion];
}

// 主动发起话题：根据记忆与最近聊天生成一句自然开场
- (void)proactiveMessageForSession:(NSString *)session
                        completion:(void (^)(NSString *text, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSMutableString *sys = [NSMutableString stringWithString:[cfg systemPromptForSession:session]];
    [sys appendString:@"\n\n【任务】你想主动给对方发一条微信，开启一个自然的话题。"];
    [sys appendString:@"\n- 像真人突然想起对方一样，结合最近聊过的事、记忆里的细节或当下时间，随口抛一个话题或关心；"];
    [sys appendString:@"\n- 一句话，5~25 字，口语、自然、不刻意，不要问“在吗”，不要说“我是AI”，不要提及这是主动消息；"];
    [sys appendString:@"\n- 只输出要发送的那一句话，不要解释。"];
    NSString *mem = [[WAMemory shared] memoryForSession:session];
    if (mem.length) [sys appendFormat:@"\n\n【长期记忆】\n%@", mem];
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:14];
    NSMutableString *tr = [NSMutableString string];
    for (WAMessage *m in hist) {
        [tr appendFormat:@"%@：%@\n", m.isSelf ? @"我" : @"对方", m.text];
    }
    NSString *usr = [NSString stringWithFormat:@"最近聊天记录：\n%@\n请写一句我现在主动发过去的话。", tr.length ? tr : @"（最近没有聊天记录，可以结合记忆自然问候或分享一个小事）"];
    [self completeWithSystemPrompt:sys userPrompt:usr maxTokens:128 completion:^(NSString *text, NSError *error) {
        if (error) { if (completion) completion(nil, error); return; }
        NSString *line = text;
        NSArray *lines = [line componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        for (NSString *l in lines) {
            NSString *t = [l stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length) { line = t; break; }
        }
        if (completion) completion(line, nil);
    }];
}

- (void)summarizeSession:(NSString *)session
                   count:(NSInteger)count
              completion:(void (^)(NSString *summary, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSInteger need = count > 0 ? count : cfg.summaryMessageCount;
    [self buildSummaryRequest:session count:need completion:completion];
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
