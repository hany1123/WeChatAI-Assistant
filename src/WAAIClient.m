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
    if (!img) {
        WADiagLog(@"图片解码失败: %@ (%lu 字节)", path.lastPathComponent, (unsigned long)raw.length);
        return nil;
    }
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

// Anthropic Messages 端点：Dots 官方文档里 /v1/messages 明确支持 base64 图片（/v1/chat/completions 的
// image_url 只写了“模型服务可访问的公开 URL”，实测 data URI 会被忽略导致模型说看不到图）
- (NSString *)anthropicMessagesURL {
    NSString *u = [self endpointURL];
    NSString *suffix = @"/chat/completions";
    if ([u hasSuffix:suffix]) {
        return [[u substringToIndex:u.length - suffix.length] stringByAppendingString:@"/messages"];
    }
    return [u stringByAppendingString:@"/messages"];
}

- (NSDictionary *)anthropicImageBlockFromDataURI:(NSString *)dataURI {
    if (![dataURI hasPrefix:@"data:"]) return nil;
    NSRange comma = [dataURI rangeOfString:@","];
    if (comma.location == NSNotFound) return nil;
    NSString *meta = [dataURI substringWithRange:NSMakeRange(5, comma.location - 5)];
    NSString *b64 = [dataURI substringFromIndex:comma.location + 1];
    if (!b64.length) return nil;
    NSString *mime = @"image/jpeg";
    NSRange semi = [meta rangeOfString:@";"];
    NSString *m = semi.location == NSNotFound ? meta : [meta substringToIndex:semi.location];
    if (m.length && [m containsString:@"/"]) mime = m;
    return @{@"type": @"image", @"source": @{@"type": @"base64", @"media_type": mime, @"data": b64}};
}

- (NSDictionary *)anthropicBodyFromOpenAIPayload:(NSArray *)payload systemPrompt:(NSString *)sys maxTokens:(NSInteger)maxTokens {
    NSMutableArray *amsg = [NSMutableArray array];
    for (NSDictionary *m in payload) {
        if (![m isKindOfClass:[NSDictionary class]]) continue;
        NSString *role = WAStringOrEmpty(m[@"role"]);
        if (!role.length || [role isEqualToString:@"system"]) continue;
        id content = m[@"content"];
        NSMutableArray *blocks = [NSMutableArray array];
        if ([content isKindOfClass:[NSString class]]) {
            [blocks addObject:@{@"type": @"text", @"text": content}];
        } else if ([content isKindOfClass:[NSArray class]]) {
            for (id b in (NSArray *)content) {
                if (![b isKindOfClass:[NSDictionary class]]) continue;
                NSString *t = WAStringOrEmpty(b[@"type"]);
                if ([t isEqualToString:@"text"]) {
                    NSString *tx = WAStringOrEmpty(b[@"text"]);
                    if (tx.length) [blocks addObject:@{@"type": @"text", @"text": tx}];
                } else if ([t isEqualToString:@"image_url"]) {
                    id img = b[@"image_url"];
                    NSString *url = [img isKindOfClass:[NSDictionary class]] ? WAStringOrEmpty(img[@"url"]) : @"";
                    if ([url hasPrefix:@"data:"]) {
                        NSDictionary *ib = [self anthropicImageBlockFromDataURI:url];
                        if (ib) [blocks addObject:ib];
                    } else if (url.length) {
                        [blocks addObject:@{@"type": @"image", @"source": @{@"type": @"url", @"url": url}}];
                    }
                }
            }
        }
        if (!blocks.count) continue;
        NSDictionary *last = amsg.lastObject;
        if (last && [WAStringOrEmpty(last[@"role"]) isEqualToString:role]) {
            NSMutableArray *merged = [NSMutableArray arrayWithArray:last[@"content"]];
            [merged addObjectsFromArray:blocks];
            [amsg replaceObjectAtIndex:amsg.count - 1 withObject:@{@"role": role, @"content": merged}];
        } else {
            [amsg addObject:@{@"role": role, @"content": blocks}];
        }
    }
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    body[@"model"] = WAConfig.shared.model.length ? WAConfig.shared.model : @"dots3-note-prev";
    body[@"max_tokens"] = @(MAX(64, maxTokens));
    body[@"stream"] = @NO;
    if (sys.length) body[@"system"] = sys;
    body[@"thinking"] = @{@"type": @"disabled"};
    body[@"messages"] = amsg;
    return body;
}

- (void)postAnthropicMessages:(NSArray *)payload
                 systemPrompt:(NSString *)sys
                    maxTokens:(NSInteger)maxTokens
                   completion:(void (^)(NSString *text, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSDictionary *body = [self anthropicBodyFromOpenAIPayload:payload systemPrompt:sys maxTokens:maxTokens];
    NSData *json = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    if (!json) {
        if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:3 userInfo:@{NSLocalizedDescriptionKey: @"请求体序列化失败"}]);
        return;
    }
    NSString *urlStr = [self anthropicMessagesURL];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:MAX(20, cfg.timeout)];
    req.HTTPMethod = @"POST";
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:@"2023-06-01" forHTTPHeaderField:@"anthropic-version"];
    if (cfg.apiKey.length) {
        [req setValue:cfg.apiKey forHTTPHeaderField:@"api-key"];
        [req setValue:[NSString stringWithFormat:@"Bearer %@", cfg.apiKey] forHTTPHeaderField:@"Authorization"];
    }
    req.HTTPBody = json;
    NSDate *start = [NSDate date];
    WADiagLog(@"Anthropic 多模态请求开始: %@ model=%@ 字节=%lu", urlStr, body[@"model"], (unsigned long)json.length);
    NSURLSessionConfiguration *sconf = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    sconf.timeoutIntervalForRequest = MAX(20, cfg.timeout);
    sconf.timeoutIntervalForResource = MAX(30, cfg.timeout + 15);
    NSURLSession *session = [NSURLSession sessionWithConfiguration:sconf];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        [session finishTasksAndInvalidate];
        double elapsed = -[start timeIntervalSinceNow];
        if (error) {
            WADiagLog(@"Anthropic 多模态网络失败(%.1fs): %@", elapsed, error.localizedDescription);
            if (completion) completion(nil, error);
            return;
        }
        NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
        NSInteger code = http ? http.statusCode : 0;
        NSString *respText = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
        if (code < 200 || code >= 300) {
            WADiagLog(@"Anthropic 多模态 HTTP %ld: %@", (long)code, [respText substringToIndex:MIN(respText.length, 240)]);
            if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:code userInfo:
                @{NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Anthropic 接口返回 HTTP %ld", (long)code]}]);
            return;
        }
        NSDictionary *obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *contentArr = [obj isKindOfClass:[NSDictionary class]] ? obj[@"content"] : nil;
        NSMutableString *text = [NSMutableString string];
        if ([contentArr isKindOfClass:[NSArray class]]) {
            for (id b in contentArr) {
                if (![b isKindOfClass:[NSDictionary class]]) continue;
                if ([WAStringOrEmpty(b[@"type"]) isEqualToString:@"text"]) {
                    NSString *t = WAStringOrEmpty(b[@"text"]);
                    if (t.length) [text appendString:t];
                }
            }
        }
        NSString *out = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!out.length) {
            WADiagLog(@"Anthropic 多模态返回空文本(%.1fs) 响应=%@", elapsed, [respText substringToIndex:MIN(respText.length, 200)]);
            if (completion) completion(nil, [NSError errorWithDomain:@"WAAI" code:4 userInfo:@{NSLocalizedDescriptionKey: @"模型返回内容为空"}]);
            return;
        }
        WADiagLog(@"Anthropic 多模态请求完成(%.1fs) 长度=%lu", elapsed, (unsigned long)out.length);
        if (completion) completion(out, nil);
    }];
    [task resume];
}

- (void)sendPlainFallbackFromMessages:(NSArray *)messages
                         systemPrompt:(NSString *)sys
                            maxTokens:(NSInteger)maxTokens
                             expected:(NSString *)expected
                              isVideo:(BOOL)isVideo
                           completion:(void (^)(NSString *text, NSError *error))completion {
    NSMutableArray *plain = [NSMutableArray arrayWithArray:messages];
    NSDictionary *last = plain.lastObject;
    if (last && [last[@"content"] isKindOfClass:[NSArray class]]) {
        [plain removeLastObject];
        NSString *fb = expected.length ? expected : (isVideo ? @"[对方发来一段视频]" : @"[对方发来一张图片]");
        [plain addObject:@{@"role": @"user", @"content": fb}];
    }
    NSMutableArray *payload2 = [NSMutableArray arrayWithObject:@{@"role": @"system", @"content": sys}];
    [payload2 addObjectsFromArray:plain];
    [self postMessages:payload2 systemPrompt:sys maxTokens:maxTokens completion:completion];
}

- (NSMutableArray<NSDictionary *> *)messagesForSession:(NSString *)session limit:(NSInteger)limit {
    NSArray<WAMessage *> *hist = [WAHistory.shared recentMessagesForSession:session limit:limit];
    NSMutableArray *arr = [NSMutableArray array];
    BOOL isGroup = [session containsString:@"@chatroom"];
    BOOL isFileHelper = [[session lowercaseString] isEqualToString:@"filehelper"];
    for (WAMessage *m in hist) {
        NSString *text = m.text.length ? m.text : @"";
        // 文件传输助手测试里，用户自己打的字是“发给对方的测试内容”，不是 AI 的回复：
        // 历史里全由本人账号发出，必须把 AI 的回复（isAI）和用户测试内容区分开，
        // 否则模型会看到一串自问自答、把自己说过的测试词当口癖照抄。
        BOOL selfAsUser = isFileHelper && m.isSelf && !m.isAI;
        if ([text isEqualToString:@"[图片]"]) {
            text = (m.isSelf && !selfAsUser) ? @"[我发了一张图片]" : @"[对方发来一张图片]";
        } else if ([text isEqualToString:@"[视频]"]) {
            text = (m.isSelf && !selfAsUser) ? @"[我发了一段视频]" : @"[对方发来一段视频]";
        }
        if (selfAsUser) {
            // 旧版本历史里，同一条测试消息的“对方副本”和“自发副本”会同时存在：去重只留对方副本
            BOOL dup = NO;
            for (WAMessage *o in hist) {
                if (o == m || o.isSelf) continue;
                if ([o.text isEqualToString:m.text] && fabs(o.timestamp - m.timestamp) < 15.0) { dup = YES; break; }
            }
            if (dup) continue;
        }
        if (m.isSelf && !selfAsUser) {
            // 折叠重复的旧回复：历史上自己说过完全相同的句子只保留最新一条，避免模型复读
            for (NSInteger i = (NSInteger)arr.count - 1; i >= 0; i--) {
                NSDictionary *d = arr[(NSUInteger)i];
                if (![d isKindOfClass:[NSDictionary class]]) continue;
                if ([WAStringOrEmpty(d[@"role"]) isEqualToString:@"assistant"] &&
                    [WAStringOrEmpty(d[@"content"]) isEqualToString:text]) {
                    [arr removeObjectAtIndex:(NSUInteger)i];
                }
            }
            [arr addObject:@{@"role": @"assistant", @"content": text}];
        } else {
            NSString *label = (!selfAsUser && isGroup && m.senderName.length) ?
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
    if ([self isDotsEndpoint]) {
        // 关闭深度思考：聊天场景更快、避免 token 全花在 reasoning 上导致 content 为空
        body[@"chat_template_kwargs"] = @{@"enable_thinking": @NO};
    }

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
        // Dots API 文档要求 api-key 请求头；同时保留 Authorization 以兼容 OpenAI 风格网关
        [req setValue:cfg.apiKey forHTTPHeaderField:@"api-key"];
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
    // 把最近已发过的回复列出来，明确禁止再说，专治换着花样复读
    if (cfg.styleMimicEnabled) {
        NSArray<WAMessage *> *recent = [WAHistory.shared recentMessagesForSession:session limit:10];
        NSMutableArray<NSString *> *recentAi = [NSMutableArray array];
        BOOL isFileHelper = [[session lowercaseString] isEqualToString:@"filehelper"];
        for (NSInteger i = (NSInteger)recent.count - 1; i >= 0 && recentAi.count < 3; i--) {
            WAMessage *m = recent[(NSUInteger)i];
            if (!m.isSelf) continue;
            if (isFileHelper && !m.isAI) continue; // 测试消息不是 AI 说过的话
            NSString *t = [m.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length < 2 || [t hasPrefix:@"["] || [recentAi containsObject:t]) continue;
            [recentAi addObject:t];
        }
        if (recentAi.count) {
            [extra appendString:@"\n\n【你最近已经说过的原话（这次绝对不要重复，也不要换个说法说同一个意思）】"];
            for (NSString *t in recentAi) [extra appendFormat:@"\n· %@", t];
        }
    }
    [extra appendString:@"\n\n【最后提醒·按这个执行】"];
    [extra appendString:@"\n- 你就是本人在回微信：这次只发一句话，最多 15 个字，超过就是错的。"];
    [extra appendString:@"\n- 不解释不总结不分点，不反问结尾，不每句加表情（最多 1 个），不堆感叹号/波浪号。"];
    [extra appendString:@"\n- 禁止用括号写神态、动作或心理描写（如括号里写坏笑、叹气、摸摸头这类表演式表达），一律不要；想带情绪时只用微信自带表情代码（[微笑][偷笑][捂脸][坏笑][流泪][叹气][旺柴][吃瓜][强]），整条最多 1 个，不要用系统 emoji。"];
    [extra appendString:@"\n- 严禁这些 AI 腔：“作为AI”“我理解你”“我明白”“当然可以”“确实”“总的来说”“首先/其次”“希望对你有帮助”“如果你需要随时告诉我”“听起来你…”“这很有趣”“值得注意的是”。"];
    [extra appendString:@"\n- 严禁假装发图/发文件：不要输出“[我发了一张图片]”“[我发了一段视频]”这类占位；你发不了图片，被要求发图就直说发不了，或直接回答对方的问题。"];
    [extra appendString:@"\n- 少用完整书面句，能省就省：嗯、啊？、行、哈哈、真的假的、咋了、我去、服了，比长句更像人。"];
    [extra appendString:@"\n- 对方发图/视频时，先结合前面聊天想清楚他为什么发（回应你之前的话、证明、分享、求助、吐槽…），直接接那个意图，不要描述画面。"];
    [extra appendString:@"\n- 绝对不要复读自己之前说过的话或句式；每一轮都要针对对方最新一句给出新的说法。"];
    [extra appendString:@"\n- 禁止原样复述对方的话：不要把对方刚发的词或句子重复一遍当作回答（例如对方说“测试”你只回“测试”是错的），要给出有实际内容的新回应。"];
    return extra;
}

- (NSString *)videoDataURIForPath:(NSString *)path {
    if (!path.length) return nil;
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    long long size = [[attr objectForKey:NSFileSize] longLongValue];
    if (size <= 0) return nil;
    if (size > 6LL * 1024 * 1024) {
        WADiagLog(@"视频文件过大(%.1fMB > 6MB)，跳过 base64 上传", size / 1048576.0);
        return nil;
    }
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    NSString *ext = path.pathExtension.lowercaseString ?: @"";
    NSString *mime = [ext isEqualToString:@"mov"] ? @"video/quicktime" : @"video/mp4";
    WADiagLog(@"视频编码: %@ -> %@ %luKB", path.lastPathComponent, mime, (unsigned long)(data.length / 1024));
    return [NSString stringWithFormat:@"data:%@;base64,%@", mime, [data base64EncodedStringWithOptions:0]];
}

// 是否为 Dots（小红书 Dots Studio）接口：文档要求 api-key 头、内容支持 video_url、可用 chat_template_kwargs.enable_thinking 关闭深度思考
- (BOOL)isDotsEndpoint {
    NSString *u = [self endpointURL].lowercaseString;
    if ([u containsString:@"askdiandian"] || [u containsString:@"dots.ai"]) return YES;
    return [WAConfig.shared.model.lowercaseString containsString:@"dots"];
}

- (BOOL)isEmojiSequence:(NSString *)seq {
    if (!seq.length) return NO;
    NSData *d = [seq dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
    if (d.length < 4) return NO;
    uint32_t cp = 0;
    [d getBytes:&cp length:4];
    if ((cp >= 0x1F000 && cp <= 0x1FAFF) || (cp >= 0x2600 && cp <= 0x27BF) || (cp >= 0x2B00 && cp <= 0x2BFF)) return YES;
    return NO;
}

// 括号里的文字是否像“坏笑 / 叹气 / 摸摸头”这类表演式的神态动作描写
- (BOOL)isStageDirectionText:(NSString *)inner {
    if (inner.length < 1 || inner.length > 12) return NO;
    NSString *t = [inner stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return NO;
    static NSString * const kWords =
        @"坏笑|偷笑|奸笑|冷笑|苦笑|微笑|大笑|憨笑|傻笑|笑死|笑哭|笑喷|笑cry|咧嘴|龇牙|呲牙|嘿嘿|哈哈|嘻嘻|"
        @"叹气|无奈|无语|沉默|尴尬|认真|严肃|一本正经|委屈|巴巴|无辜|害羞|脸红|得意|傲娇|生气|愤怒|抓狂|崩溃|"
        @"震惊|惊讶|疑惑|心虚|嫌弃|不屑|期待|兴奋|激动|开心|高兴|难过|伤心|流泪|抽泣|哽咽|快哭|"
        @"点头|摇头|歪头|低头|抬头|转头|回头|摸头|摸摸|拍拍|拍肩|抱抱|拥抱|比心|鼓掌|拍手|叉腰|耸肩|摊手|挥手|摆手|招手|举手|"
        @"扶额|托腮|捂脸|捂嘴|挑眉|皱眉|眯眼|翻白眼|白眼|瞪眼|眨眼|wink|撇嘴|嘟嘴|抿嘴|咬唇|吐舌|咳嗽|清嗓|喝水|深吸|哈欠|伸懒腰|"
        @"打滚|瘫|溜了|跑路|躲|转身|探头|冒头|围观|吃瓜|狗头|doge|smile|laugh|sigh|shrug|facepalm|nod|thinking|chuckle|grin|smirk|blush|panic|sweat|speechless|awkward|serious|shy|cry|sad|happy|angry|confused";
    if (t.length >= 2 && [kWords containsString:t]) return YES;
    NSString *low = t.lowercaseString;
    if (low.length >= 2 && [kWords containsString:low]) return YES;
    // 以身体部位/表情相关字结尾（如 搓手、捏脸、眨巴眼、吐舌头）
    static NSString * const kEnds = @"笑脸眼头手嘴心气声眉鼻耳牙唇舌腮腰脚腿肩背胸肚泪汗抱拍摇点转眨瞪眯捂摊耸叉挥摆招举哭喊叫盯瞧瞅";
    unichar last = [t characterAtIndex:t.length - 1];
    if ([kEnds rangeOfString:[NSString stringWithCharacters:&last length:1]].location != NSNotFound) return YES;
    return NO;
}

// 删除括号/星号包裹的表情、神态、动作描写，防止发出“（坏笑）”这类文字
- (NSString *)stripStageDirections:(NSString *)s {
    if (!s.length) return s;
    NSMutableString *res = [NSMutableString string];
    NSUInteger i = 0, n = s.length;
    while (i < n) {
        unichar c = [s characterAtIndex:i];
        unichar closeC = 0;
        if (c == 0xFF08) closeC = 0xFF09;       // （）
        else if (c == 0x3010) closeC = 0x3011;  // 【】
        else if (c == '(') closeC = ')';
        else if (c == '*') closeC = '*';
        if (closeC) {
            NSString *closeStr = [NSString stringWithCharacters:&closeC length:1];
            NSRange r = [s rangeOfString:closeStr options:0 range:NSMakeRange(i + 1, n - i - 1)];
            if (r.location != NSNotFound) {
                NSUInteger innerLen = r.location - i - 1;
                if (innerLen > 0 && innerLen <= 12) {
                    NSString *inner = [s substringWithRange:NSMakeRange(i + 1, innerLen)];
                    if ([self isStageDirectionText:inner]) { i = r.location + 1; continue; }
                }
            }
        }
        NSRange cr = [s rangeOfComposedCharacterSequenceAtIndex:i];
        [res appendString:[s substringWithRange:cr]];
        i = cr.location + cr.length;
    }
    return res;
}

// 只保留微信自带表情代码（如 [微笑] [捂脸]），整条最多 1 个；非官方/自造的方括号占位直接丢弃
- (NSString *)sanitizeWeChatEmojiCodes:(NSString *)s found:(BOOL *)found {
    if (found) *found = NO;
    if (!s.length) return s ?: @"";
    static NSString * const kOfficial =
        @"微笑 撇嘴 色 发呆 得意 流泪 害羞 闭嘴 睡 大哭 尴尬 发怒 调皮 呲牙 惊讶 难过 酷 冷汗 抓狂 吐 偷笑 愉快 白眼 傲慢 饥饿 困 惊恐 流汗 憨笑 悠闲 奋斗 咒骂 疑问 嘘 晕 折磨 衰 骷髅 敲打 再见 擦汗 抠鼻 鼓掌 糗大了 坏笑 左哼哼 右哼哼 哈欠 鄙视 委屈 快哭了 阴险 亲亲 吓 可怜 菜刀 西瓜 啤酒 篮球 乒乓 咖啡 饭 猪头 玫瑰 凋谢 示爱 爱心 心碎 蛋糕 闪电 炸弹 刀 足球 瓢虫 便便 月亮 太阳 礼物 拥抱 强 弱 握手 胜利 抱拳 勾引 拳头 差劲 爱你 NO OK 爱情 飞吻 跳跳 发抖 怄火 转圈 磕头 回头 跳绳 投降 激动 乱舞 献吻 左太极 右太极 嘿哈 捂脸 奸笑 机智 皱眉 耶 吃瓜 加油 汗 天啊 翻白眼 破涕为笑 旺柴 社会社会 打脸 哇 叹气 苦涩 裂开 让我看看 666 可爱 好的 收到 辛苦了 摸鱼 柠檬 跪了 生病 难受 炸了";
    static NSString * const kAlias = @"狗头=旺柴|doge=旺柴|Doge=旺柴|笑cry=流泪|笑哭=流泪|捂脸笑=捂脸|偷笑=偷笑|no=NO|ok=OK";
    NSArray<NSString *> *official = [kOfficial componentsSeparatedByString:@" "];
    NSArray<NSString *> *aliases = [kAlias componentsSeparatedByString:@"|"];
    NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
    NSMutableString *out = [NSMutableString string];
    BOOL kept = NO;
    NSUInteger i = 0, n = s.length;
    while (i < n) {
        unichar c = [s characterAtIndex:i];
        if (c == '[') {
            NSRange r = [s rangeOfString:@"]" options:0 range:NSMakeRange(i + 1, n - i - 1)];
            if (r.location != NSNotFound) {
                NSUInteger innerLen = r.location - i - 1;
                if (innerLen >= 1 && innerLen <= 6) {
                    NSString *inner = [s substringWithRange:NSMakeRange(i + 1, innerLen)];
                    // 仅纯中文/字母的方括号内容视作表情代码候选；含数字或符号的当普通文本保留
                    if ([[inner stringByTrimmingCharactersInSet:letters] length] == 0) {
                        NSString *mapped = inner;
                        if (![official containsObject:mapped]) {
                            for (NSString *pair in aliases) {
                                NSArray<NSString *> *kv = [pair componentsSeparatedByString:@"="];
                                if (kv.count == 2 && [kv[0] isEqualToString:mapped]) { mapped = kv[1]; break; }
                            }
                        }
                        if ([official containsObject:mapped]) {
                            if (!kept) {
                                [out appendFormat:@"[%@]", mapped];
                                kept = YES;
                                if (found) *found = YES;
                            }
                        }
                        // 未匹配官方表情（如自造 [狗头] 或占位文字）直接丢弃
                        i = r.location + 1;
                        continue;
                    }
                }
            }
        }
        NSRange cr = [s rangeOfComposedCharacterSequenceAtIndex:i];
        [out appendString:[s substringWithRange:cr]];
        i = cr.location + cr.length;
    }
    return out;
}

// 回复后处理：去 Markdown/换行、清理括号表演式描写、只留微信表情、压重复标点、硬性截短到 45 字以内（优先在句末标点断）
- (NSString *)shortenReply:(NSString *)text {
    if (!text.length) return text;
    NSString *s = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    s = [s stringByReplacingOccurrencesOfString:@"**" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"__" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"`" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"#" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *beforeClean = s;
    s = [self stripStageDirections:s];
    BOOL hasWeChatEmoji = NO;
    s = [self sanitizeWeChatEmojiCodes:s found:&hasWeChatEmoji];
    if (![s isEqualToString:beforeClean]) {
        WADiagLog(@"已清理括号表情/非微信表情: %lu -> %lu 字", (unsigned long)beforeClean.length, (unsigned long)s.length);
    }
    s = [s stringByReplacingOccurrencesOfString:@"  " withString:@" "];
    NSArray<NSArray<NSString *> *> *pairs = @[@[@"！！", @"！"], @[@"？？", @"？"], @[@"。。", @"。"], @[@"，，", @"，"], @[@"~~~~", @"~"], @[@"~~", @"~"], @[@"!!", @"!"], @[@"??", @"?"], @[@" ，", @"，"], @[@" 。", @"。"], @[@"！ ", @"！"], @[@"？ ", @"？"]];
    for (NSInteger k = 0; k < 3; k++) {
        for (NSArray<NSString *> *pr in pairs) s = [s stringByReplacingOccurrencesOfString:pr[0] withString:pr[1]];
    }
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"，,、；;：: "]];
    NSMutableString *out = [NSMutableString string];
    NSInteger emojiCount = hasWeChatEmoji ? 1 : 0;
    NSUInteger i = 0;
    while (i < s.length) {
        NSRange cr = [s rangeOfComposedCharacterSequenceAtIndex:i];
        NSString *seq = [s substringWithRange:cr];
        if ([self isEmojiSequence:seq]) {
            if (emojiCount < 1) { [out appendString:seq]; emojiCount++; }
        } else if (![seq isEqualToString:@"\uFE0F"] && ![seq isEqualToString:@"\u200D"]) {
            [out appendString:seq];
        }
        i = cr.location + cr.length;
    }
    s = [out stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    static const NSUInteger kMaxLen = 45;
    if (s.length > kMaxLen) {
        NSCharacterSet *stops = [NSCharacterSet characterSetWithCharactersInString:@"。！？!?~—…"];
        NSUInteger cut = 0;
        NSUInteger idx = 0;
        while (idx < s.length && idx <= kMaxLen + 4) {
            NSRange cr = [s rangeOfComposedCharacterSequenceAtIndex:idx];
            NSString *seq = [s substringWithRange:cr];
            unichar c0 = seq.length ? [seq characterAtIndex:0] : 0;
            if (c0 && [stops characterIsMember:c0]) {
                NSUInteger end = cr.location + cr.length;
                if (idx >= 6) { cut = end; if (cut >= 20) break; }
            }
            idx = cr.location + cr.length;
        }
        if (cut > 0 && cut <= kMaxLen + 6) {
            s = [s substringToIndex:cut];
        } else {
            NSMutableString *t = [NSMutableString string];
            NSUInteger p = 0;
            while (p < s.length) {
                NSRange cr = [s rangeOfComposedCharacterSequenceAtIndex:p];
                if (t.length + cr.length > kMaxLen) break;
                [t appendString:[s substringWithRange:cr]];
                p = cr.location + cr.length;
            }
            s = t;
        }
        s = [s stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"，,、；;：: "]];
    }
    return s;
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
    [self buildChatRequestForSession:session trigger:trigger completion:^(NSString *reply, NSError *error) {
        NSString *out = (error || !reply.length) ? reply : [self shortenReply:reply];
        if (out && reply && out.length != reply.length) {
            WADiagLog(@"回复长度治理: %lu -> %lu 字", (unsigned long)reply.length, (unsigned long)out.length);
        }
        if (completion) completion(out, error);
    }];
}

- (void)buildChatRequestForSession:(NSString *)session
                           trigger:(WAMessage *)trigger
                        completion:(void (^)(NSString *reply, NSError *error))completion {
    WAConfig *cfg = WAConfig.shared;
    NSInteger limit = MAX(4, cfg.historyMaxMessages);
    NSMutableArray *messages = [self messagesForSession:session limit:limit];
    WADiagLog(@"buildChatRequest: %@ 上下文=%lu 条 (triggerType=%u)", session, (unsigned long)messages.count, trigger ? trigger.messageType : 0);
    BOOL isImage = trigger && trigger.messageType == 3;
    BOOL isVideo = trigger && trigger.messageType == 43;
    BOOL isMedia = isImage || isVideo;
    NSString *imageDataURI = nil;
    NSString *videoDataURI = nil;
    BOOL mediaAttached = NO;
    if (isImage && cfg.visionEnabled && trigger.imagePath.length) {
        imageDataURI = [self imageDataURIForPath:trigger.imagePath];
        if (!imageDataURI.length) WADiagLog(@"图片触发: 读取/编码失败 path=%@", trigger.imagePath.lastPathComponent);
    }
    if (isVideo && cfg.visionEnabled) {
        if (trigger.videoPath.length) {
            videoDataURI = [self videoDataURIForPath:trigger.videoPath];
            if (!videoDataURI.length) WADiagLog(@"视频触发: 视频读取/编码失败或超出大小上限 path=%@", trigger.videoPath.lastPathComponent);
        }
        if (!videoDataURI.length && trigger.imagePath.length) {
            // 视频过大或未落盘时，退化为发送视频封面/缩略图
            imageDataURI = [self imageDataURIForPath:trigger.imagePath];
            if (imageDataURI.length) WADiagLog(@"视频触发: 退化发送封面图 %@", trigger.imagePath.lastPathComponent);
        }
    }
    NSString *expected = nil;
    if (trigger && trigger.text.length) {
        if (isImage) {
            expected = trigger.isSelf ? @"[我发了一张图片]" : @"[对方发来一张图片]";
        } else if (isVideo) {
            expected = trigger.isSelf ? @"[我发了一段视频]" : @"[对方发来一段视频]";
        } else if (trigger.isSelf) {
            expected = trigger.text;
        } else if ([session containsString:@"@chatroom"] && trigger.senderName.length) {
            expected = [NSString stringWithFormat:@"%@: %@", trigger.senderName, trigger.text];
        } else {
            expected = trigger.text;
        }
        id content = expected;
        if (!trigger.isSelf) {
            NSMutableArray *blocks = nil;
            if (videoDataURI.length) {
                blocks = [NSMutableArray array];
                [blocks addObject:@{@"type": @"text", @"text": expected}];
                [blocks addObject:@{@"type": @"video_url", @"video_url": @{@"url": videoDataURI}}];
                mediaAttached = YES;
                WADiagLog(@"视频触发: 已附带视频给模型 (约 %lu KB)", (unsigned long)(videoDataURI.length / 1365));
            } else if (imageDataURI.length) {
                blocks = [NSMutableArray array];
                NSString *cap = expected;
                if ([session containsString:@"@chatroom"] && trigger.senderName.length) {
                    cap = [NSString stringWithFormat:@"%@: %@", trigger.senderName, expected];
                }
                [blocks addObject:@{@"type": @"text", @"text": cap}];
                NSMutableDictionary *imgObj = [NSMutableDictionary dictionary];
                imgObj[@"url"] = imageDataURI;
                if ([self isDotsEndpoint]) imgObj[@"detail"] = @"medium";
                [blocks addObject:@{@"type": @"image_url", @"image_url": imgObj}];
                mediaAttached = YES;
                if (!isVideo) WADiagLog(@"图片触发: 已附带图片给模型 (约 %lu KB)", (unsigned long)(imageDataURI.length / 1365));
            }
            if (blocks.count) content = blocks;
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
    if (isMedia) {
        if (mediaAttached) {
            if (isVideo) {
                sys = [sys stringByAppendingString:@"\n\n【提示】对方刚发来一段视频，视频已附在最后一条消息里。不要只做视频描述：请先结合前面整段聊天记录，推断对方发这段视频的目的（例如回应你刚问的话、分享当下生活、证明某事、想让你吐槽/出主意、接梗开玩笑等），再像真人一样针对这个目的自然回应。视频里的关键细节可用来支撑你的回应，但不要逐条复述画面，不要只说“收到视频”，不要提 AI。"];
            } else {
                sys = [sys stringByAppendingString:@"\n\n【提示】对方刚发来一张图片，图片已附在最后一条消息里。不要只做看图描述：请先结合前面整段聊天记录，推断对方发这张图的目的（例如回应你刚问的话、拿图证明某事、征求你的意见、分享当下生活、想让你吐槽或出主意、接梗开玩笑等），再像真人一样针对这个目的自然回应。图里的关键细节可以用来支撑你的回应，但不要逐条描述画面，不要只说“收到图片”，不要提 AI。"];
            }
        } else if (isVideo) {
            sys = [sys stringByAppendingString:@"\n\n【提示】对方刚发来一段视频，但你此刻看不到视频内容。请结合前面整段聊天记录推断对方发视频可能想表达什么，像真人一样自然接一句（比如顺着上下文回应，或让对方说说视频里有什么），不要编造内容，也不要提 AI 或“无法识别视频”。"];
        } else {
            sys = [sys stringByAppendingString:@"\n\n【提示】对方刚发来一张图片，但你此刻看不到图片内容。请结合前面整段聊天记录推断对方发图可能想表达什么，像真人一样自然接一句（比如顺着上下文回应，或让对方说说图里是什么），不要编造图片内容，也不要提 AI 或“无法识别图片”。"];
        }
    }
    WADiagLog(@"buildChatRequest: %@ 系统提示词+拟人块=%lu 字 媒体=%@", session, (unsigned long)sys.length, mediaAttached ? @"已附带" : @"无");
    NSMutableArray *payload = [NSMutableArray arrayWithObject:@{@"role": @"system", @"content": sys}];
    [payload addObjectsFromArray:messages];
    WA_LOG(@"会话 %@ 发送 %lu 条上下文", session, (unsigned long)(payload.count - 1));
    if (!mediaAttached) {
        [self postMessages:payload systemPrompt:sys maxTokens:cfg.maxTokens completion:completion];
        return;
    }
    WADiagLog(@"多模态请求: 媒体大小 dataURI 图片=%lu KB 视频=%lu KB", (unsigned long)(imageDataURI.length / 1365), (unsigned long)(videoDataURI.length / 1365));
    if (imageDataURI.length && !videoDataURI.length && [self isDotsEndpoint]) {
        // Dots 官方 Chat Completions 文档中 image_url 要求公开 URL；base64 图片走同源的 Anthropic /v1/messages 端点
        WADiagLog(@"多模态路由: Anthropic /v1/messages base64 图片");
        [self postAnthropicMessages:payload systemPrompt:sys maxTokens:cfg.maxTokens completion:^(NSString *reply, NSError *error) {
            if (!error && reply.length) {
                if (completion) completion(reply, nil);
                return;
            }
            WADiagLog(@"Anthropic 多模态失败(%@)，改用 OpenAI 兼容多模态重试", error.localizedDescription ?: @"空回复");
            [self postMessages:payload systemPrompt:sys maxTokens:cfg.maxTokens completion:^(NSString *reply2, NSError *error2) {
                if (error2 && (error2.code == 400 || error2.code == 415 || error2.code == 422)) {
                    WADiagLog(@"多模态请求被拒(HTTP %ld)，降级纯文本重试: %@", (long)error2.code, error2.localizedDescription);
                    [self sendPlainFallbackFromMessages:messages systemPrompt:sys maxTokens:cfg.maxTokens expected:expected isVideo:isVideo completion:completion];
                    return;
                }
                if (completion) completion(reply2, error2);
            }];
        }];
        return;
    }
    [self postMessages:payload systemPrompt:sys maxTokens:cfg.maxTokens completion:^(NSString *reply, NSError *error) {
        if (error && (error.code == 400 || error.code == 415 || error.code == 422)) {
            // 服务端不接受多模态内容/格式时，降级成纯文本占位重试，保证至少有回复
            WADiagLog(@"多模态请求被拒(HTTP %ld)，降级纯文本重试: %@", (long)error.code, error.localizedDescription);
            [self sendPlainFallbackFromMessages:messages systemPrompt:sys maxTokens:cfg.maxTokens expected:expected isVideo:isVideo completion:completion];
            return;
        }
        if (completion) completion(reply, error);
    }];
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
        line = [self shortenReply:line];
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
