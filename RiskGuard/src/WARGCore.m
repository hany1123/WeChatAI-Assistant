#import "WARGPrefix.h"

// ============================================================================
// WARiskGuard v1.0.0 —— 独立风控伪装插件（不并入自动回复/密友插件）
// 全部通过 Objective-C runtime 按类名 + 选择器名安装，不依赖固定偏移，
// 找不到的类/方法只记录日志并跳过，保证不同微信版本都不会崩溃。
// ============================================================================

static const char *const WARGVersionString = "1.0.7";
static NSString *const WARGDefaultBundleId = @"com.tencent.xin";
static NSString *const WARGDefaultDisplayName = @"微信";

// ---- 运行开关（可由 Documents/WARiskGuard/config.json 覆盖）----
static BOOL gSpoofDeviceXml = YES;
static BOOL gSpoofBundleId = YES;
static BOOL gBlockConsistency = YES;
static BOOL gBlockSecReport = YES;
static BOOL gBlockClientCheck = YES;
static BOOL gBlockGogwcs = YES;
static BOOL gFakeProductionSignature = YES;
static BOOL gRearmHooks = YES;
static NSString *gFakeBundleId = nil;
static NSString *gFakeDisplayName = nil;

// ---- hook 统计 ----
static int gHookAttempted = 0;
static int gHookInstalled = 0;

// ============================================================================
// 通用小工具
// ============================================================================

static NSString *WARGTail(NSString *s, NSUInteger maxLen) {
    if (!s) return @"(nil)";
    if (s.length <= maxLen) return s;
    return [NSString stringWithFormat:@"…(len=%lu)…%@", (unsigned long)s.length,
            [s substringFromIndex:s.length - maxLen]];
}

static NSString *WARGTailObject(id obj, NSUInteger maxLen) {
    if (!obj) return @"(nil)";
    NSString *s = nil;
    if ([obj isKindOfClass:[NSString class]]) {
        s = (NSString *)obj;
    } else if ([obj isKindOfClass:[NSData class]]) {
        s = [[NSString alloc] initWithData:(NSData *)obj encoding:NSUTF8StringEncoding];
    }
    if (!s) s = [obj description];
    return WARGTail(s, maxLen);
}

static BOOL WARGBoolValue(NSDictionary *d, NSString *key, BOOL def) {
    id v = d[key];
    if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v boolValue];
    return def;
}

static NSString *WARGStringValue(NSDictionary *d, NSString *key, NSString *def) {
    id v = d[key];
    if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) return (NSString *)v;
    return def;
}

// ============================================================================
// 配置加载：Documents/WARiskGuard/config.json（首次启动自动生成默认配置）
// ============================================================================

static void WARGLoadConfig(void) {
    gFakeBundleId = WARGDefaultBundleId;
    gFakeDisplayName = WARGDefaultDisplayName;
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WARiskGuard"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *path = [dir stringByAppendingPathComponent:@"config.json"];
    NSDictionary *defaults = @{
        @"spoofDeviceXml": @YES,
        @"spoofBundleId": @YES,
        @"blockConsistency": @YES,
        @"blockSecReport": @YES,
        @"blockClientCheck": @YES,
        @"blockGogwcs": @YES,
        @"fakeProductionSignature": @YES,
        @"rearmHooks": @YES,
        @"fakeBundleId": WARGDefaultBundleId,
        @"fakeDisplayName": WARGDefaultDisplayName,
    };
    NSMutableDictionary *cfg = [defaults mutableCopy];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data.length) {
        NSError *err = nil;
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
        if ([obj isKindOfClass:[NSDictionary class]]) {
            [cfg addEntriesFromDictionary:(NSDictionary *)obj];
        } else {
            WARGDiagLog(@"config.json 解析失败(%@)，使用默认配置", err.localizedDescription ?: @"格式错误");
        }
    } else {
        NSData *out = [NSJSONSerialization dataWithJSONObject:defaults
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:nil];
        if (out) [out writeToFile:path atomically:YES];
        WARGDiagLog(@"已生成默认配置: %@", path);
    }
    gSpoofDeviceXml = WARGBoolValue(cfg, @"spoofDeviceXml", YES);
    gSpoofBundleId = WARGBoolValue(cfg, @"spoofBundleId", YES);
    gBlockConsistency = WARGBoolValue(cfg, @"blockConsistency", YES);
    gBlockSecReport = WARGBoolValue(cfg, @"blockSecReport", YES);
    gBlockClientCheck = WARGBoolValue(cfg, @"blockClientCheck", YES);
    gBlockGogwcs = WARGBoolValue(cfg, @"blockGogwcs", YES);
    gFakeProductionSignature = WARGBoolValue(cfg, @"fakeProductionSignature", YES);
    gRearmHooks = WARGBoolValue(cfg, @"rearmHooks", YES);
    gFakeBundleId = WARGStringValue(cfg, @"fakeBundleId", WARGDefaultBundleId);
    gFakeDisplayName = WARGStringValue(cfg, @"fakeDisplayName", WARGDefaultDisplayName);
    WARGDiagLog(@"配置: spoofDeviceXml=%d spoofBundleId=%d blockConsistency=%d blockSecReport=%d blockClientCheck=%d blockGogwcs=%d fakeProductionSignature=%d rearmHooks=%d fakeBundleId=%@ fakeDisplayName=%@",
                gSpoofDeviceXml, gSpoofBundleId, gBlockConsistency, gBlockSecReport, gBlockClientCheck, gBlockGogwcs,
                gFakeProductionSignature, gRearmHooks, gFakeBundleId, gFakeDisplayName);
}

// ============================================================================
// 崩溃取证：未捕获异常 / 致命信号写入 diag.txt
// ============================================================================

static int gCrashFD = -1;

static void WARGSigHandler(int sig, siginfo_t *info, void *uctx) {
    (void)uctx;
    char buf[160];
    int n = snprintf(buf, sizeof(buf), "\n!!! 致命信号 %d addr=%p\n", sig, info ? info->si_addr : NULL);
    if (n > 0 && gCrashFD >= 0) {
        ssize_t r = write(gCrashFD, buf, (size_t)n);
        (void)r;
    }
    void *frames[24];
    int nf = backtrace(frames, 24);
    for (int i = 0; i < nf; i++) {
        char line[256];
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
        if (m > 0 && gCrashFD >= 0) {
            ssize_t r = write(gCrashFD, line, (size_t)m);
            (void)r;
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void WARGExceptionHandler(NSException *e) {
    NSString *msg = [NSString stringWithFormat:@"\n!!! 未捕获异常: %@ | %@\n%@\n",
                     e.name, e.reason, [[e callStackSymbols] componentsJoinedByString:@"\n"]];
    NSData *d = [msg dataUsingEncoding:NSUTF8StringEncoding];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:WARGDiagFilePath()];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:(d.length > 6000 ? [d subdataWithRange:NSMakeRange(0, 6000)] : d)];
        [fh closeFile];
    }
}

static void WARGInstallCrashLogger(void) {
    NSSetUncaughtExceptionHandler(&WARGExceptionHandler);
    gCrashFD = open([WARGDiagFilePath() fileSystemRepresentation], O_WRONLY | O_APPEND | O_CREAT, 0644);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = WARGSigHandler;
    sa.sa_flags = SA_SIGINFO | SA_NODEFER;
    sigemptyset(&sa.sa_mask);
    const int sigs[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGTRAP};
    for (int i = 0; i < 5; i++) sigaction(sigs[i], &sa, NULL);
}

// ============================================================================
// hook 安装工具
// ============================================================================

// 把 IMP 解析成 "镜像名+偏移"，用于判断该方法是否已被第三方补丁先改过
static NSString *WARGImageOfIMP(IMP imp) {
    if (!imp) return @"(null)";
    Dl_info di;
    if (dladdr((const void *)imp, &di) && di.dli_fname) {
        NSString *path = [NSString stringWithUTF8String:di.dli_fname];
        unsigned long off = (unsigned long)((char *)imp - (char *)di.dli_fbase);
        return [NSString stringWithFormat:@"%@+0x%lx", path.lastPathComponent ?: @"?", off];
    }
    return [NSString stringWithFormat:@"%p(未解析)", (void *)imp];
}

static BOOL gHookLogQuiet = NO;   // 重挂时置 YES，避免重复打印"已安装 hook"

static BOOL WARGInstallOne(BOOL isClass, Class cls, SEL sel, IMP repl, IMP *origOut) {
    if (!cls || !sel || !repl) return NO;
    Method m = isClass ? class_getClassMethod(cls, sel) : class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP orig = method_getImplementation(m);
    if (orig == repl) return YES;
    if (origOut) *origOut = orig;
    method_setImplementation(m, repl);
    if (!gHookLogQuiet) {
        WARGDiagLog(@"已安装 hook: %c[%@ %@] 原实现=%@", isClass ? '+' : '-',
                    NSStringFromClass(cls), NSStringFromSelector(sel), WARGImageOfIMP(orig));
    }
    return YES;
}

static id WARGGetSecInfo(id self, SEL _cmd, id scene);

// 已装钩子登记表：用于自检时核对"钩子是否还在位"（是否被其它 dylib 后装覆盖）
typedef struct {
    BOOL isClass;
    Class cls;
    SEL sel;
    IMP repl;
    IMP *origOut;   // NULL 表示常数返回型（不调原实现），非 NULL 为透传型
    IMP lastHijack; // 上次巡检看到的覆盖者 IMP（用于去重，避免每轮重复刷同一条）
} WARGGHookRec;


#define WARG_MAX_HOOKS 64
static WARGGHookRec gHookRecs[WARG_MAX_HOOKS];
static int gHookRecCount = 0;

// 优先按 preferClass 指定的方法类型（类方法/实例方法）查找，找不到再试另一种，兼容不同版本
static BOOL WARGInstall(BOOL preferClass, Class cls, SEL sel, IMP repl, IMP *origOut) {
    gHookAttempted++;
    BOOL usedClass = preferClass;
    BOOL ok = WARGInstallOne(preferClass, cls, sel, repl, origOut);
    if (!ok) {
        usedClass = !preferClass;
        ok = WARGInstallOne(usedClass, cls, sel, repl, origOut);
    }
    if (!ok) {
        WARGDiagLog(@"未找到方法 %@ %@（类 %@），跳过",
                    preferClass ? @"+" : @"-", NSStringFromSelector(sel), NSStringFromClass(cls));
        return NO;
    }
    gHookInstalled++;
    if (gHookRecCount < WARG_MAX_HOOKS) {
        WARGGHookRec *r = &gHookRecs[gHookRecCount++];
        r->isClass = usedClass;
        r->cls = cls;
        r->sel = sel;
        r->repl = repl;
        r->origOut = origOut;
        r->lastHijack = NULL;
    }
    return YES;
}

// 巡检：核对每个已装钩子的当前 IMP 是否仍是本插件；被其它 dylib 覆盖时记录并按开关重新接管。
// 只对"常数返回型"（不调原实现）和带重入保护的 WARGGetSecInfo 自动重挂，
// 其余透传型只报告不重挂 —— 覆盖者若把旧 IMP 当原实现保存并回链，重挂会形成调用环。
static int WARGCheckHooks(const char *tag) {
    int hijacked = 0, changed = 0;
    for (int i = 0; i < gHookRecCount; i++) {
        WARGGHookRec *h = &gHookRecs[i];
        Method m = h->isClass ? class_getClassMethod(h->cls, h->sel) : class_getInstanceMethod(h->cls, h->sel);
        IMP cur = m ? method_getImplementation(m) : NULL;
        if (cur == h->repl) {
            h->lastHijack = NULL;
            continue;
        }
        hijacked++;
        if (cur == h->lastHijack) continue;   // 与上一轮相同，不重复刷日志
        changed++;
        WARGDiagLog(@"巡检[%s] 钩子被覆盖: %c[%@ %@] 当前实现=%@ 本插件=%p",
                    tag, h->isClass ? '+' : '-', NSStringFromClass(h->cls),
                    NSStringFromSelector(h->sel), WARGImageOfIMP(cur), (void *)h->repl);
        if (!gRearmHooks || !m) { h->lastHijack = cur; continue; }
        if (h->origOut == NULL || h->repl == (IMP)WARGGetSecInfo) {
            gHookLogQuiet = YES;
            BOOL ok = WARGInstallOne(h->isClass, h->cls, h->sel, h->repl, h->origOut);
            gHookLogQuiet = NO;
            WARGDiagLog(@"巡检[%s] %@重新接管: %c[%@ %@]（覆盖者=%@）", tag, ok ? @"已" : @"未能",
                        h->isClass ? '+' : '-', NSStringFromClass(h->cls), NSStringFromSelector(h->sel),
                        WARGImageOfIMP(cur));
            h->lastHijack = ok ? NULL : cur;
        } else {
            WARGDiagLog(@"巡检[%s] 透传型钩子不自动重挂（避免与覆盖者形成调用环）: %@", tag, NSStringFromSelector(h->sel));
            h->lastHijack = cur;
        }
    }
    if (!hijacked) {
        WARGDiagLog(@"巡检[%s] 全部 %d 个钩子在位", tag, gHookRecCount);
    } else if (!changed) {
        WARGDiagLog(@"巡检[%s] 仍有 %d 个钩子被其它插件覆盖（与上次相同，已省略明细）", tag, hijacked);
    }
    return hijacked;
}

// ============================================================================
// 常数返回 hook
// ============================================================================

static BOOL WARGReturnNO(id self, SEL _cmd) { return NO; }
static BOOL WARGReturnYES(id self, SEL _cmd) { return YES; }
static BOOL WARGReturnNOWithArg(id self, SEL _cmd, id arg) { return NO; }
static id WARGReturnEmptyArray(id self, SEL _cmd) { return @[]; }
static id WARGReturnEmptyArray2(id self, SEL _cmd, id a, long long b) { return @[]; }
static id WARGReturnEmptyStringArg(id self, SEL _cmd, id arg) { return @""; }
static void WARGVoidNoOp(id self, SEL _cmd) { (void)self; (void)_cmd; }

// ============================================================================
// 字符串拼接构造敏感类名/选择器名（避免字面量出现在二进制里）
// ============================================================================

static NSString *WARGJoin(NSArray<NSString *> *parts) {
    return [parts componentsJoinedByString:@""];
}

static NSString *WARGJailClassString(void) {
    return WARGJoin(@[@"Jail", @"Break", @"Helper"]);
}

// ============================================================================
// 1) 越狱检测类：一律返回 NO / 空
// ============================================================================

// 下发/落盘 IAP 检查路径列表的回调：原实现会把服务端下发的路径写进缓存目录，
// 这里整段拦掉，仅记录日志（检测入口本身已恒为 NO）
static void WARGBlockOnPackageListUpdated(id self, SEL _cmd, id arg) {
    (void)self; (void)_cmd;
    WARGDiagLog(@"拦截检查路径下发(onPackageListUpdated): %@", WARGTailObject(arg, 300));
}

static void WARGInstallJailHooks(void) {
    NSString *clsName = WARGJailClassString();
    Class cls = NSClassFromString(clsName);
    if (!cls) {
        WARGDiagLog(@"未找到类 %@，越狱检测 hook 跳过", clsName);
        return;
    }
    SEL selBroken = NSSelectorFromString(WARGJoin(@[@"Jail", @"Broken"]));
    SEL selIsJb = NSSelectorFromString(WARGJoin(@[@"Is", @"Jail", @"Break"]));
    SEL selHasPlugin = NSSelectorFromString(WARGJoin(@[@"HasInstall", @"Jail", @"break", @"Plugin:"]));
    WARGInstall(YES, cls, selBroken, (IMP)WARGReturnNO, NULL);
    WARGInstall(NO, cls, selIsJb, (IMP)WARGReturnNO, NULL);
    WARGInstall(NO, cls, selHasPlugin, (IMP)WARGReturnNOWithArg, NULL);
    WARGInstall(NO, cls, NSSelectorFromString(@"onPackageListUpdated:"),
                (IMP)WARGBlockOnPackageListUpdated, NULL);
}

// ============================================================================
// 2) SecModuleManager：清理环境/注入模块上报
// ============================================================================

static IMP gOrigGetSecInfo = NULL;

// 把字典序列化成与原实现一致风格的 JSON 字符串（转义 \/ → /，去掉换行）
static NSString *WARGCleanJSONString(id obj) {
    NSData *out = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    if (!out) return nil;
    NSString *clean = [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding];
    clean = [clean stringByReplacingOccurrencesOfString:@"\\/" withString:@"/"];
    clean = [clean stringByReplacingOccurrencesOfString:@"\n" withString:@""];
    clean = [clean stringByReplacingOccurrencesOfString:@"\r" withString:@""];
    return clean;
}

static NSString *WARGCallClassString(Class cls, NSString *selName) {
    if (!cls) return @"";
    SEL s = NSSelectorFromString(selName);
    if (![cls respondsToSelector:s]) return @"";
    id v = ((id (*)(id, SEL))objc_msgSend)((id)cls, s);
    if ([v isKindOfClass:[NSString class]]) return (NSString *)v;
    return v ? [v description] : @"";
}

// 原实现返回 nil（例如宿主已被第三方补丁改过）时的兜底：自己拼一份"干净"的 SecInfo
static NSString *WARGFallbackSecInfo(id scene) {
    @try {
        Class cls = NSClassFromString(@"SecModuleManager");
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        d[@"deviceName"] = WARGCallClassString(cls, @"getDeviceName");
        d[@"deviceModelName"] = WARGCallClassString(cls, @"getDeviceModelName");
        d[@"systemName"] = WARGCallClassString(cls, @"getSystemName");
        d[@"systemVersion"] = WARGCallClassString(cls, @"getSystemVersion");
        d[@"jbModInPath"] = @{@"count": @0, @"mod": @[]};
        d[@"spModInPrc"] = @{@"count": @0, @"mod": @[]};
        id ext = nil;
        SEL extSel = NSSelectorFromString(@"getSecExtendInfoWithScene:");
        if (cls && [cls respondsToSelector:extSel]) {
            ext = ((id (*)(id, SEL, id))objc_msgSend)((id)cls, extSel, scene ?: @"");
        }
        if ([ext isKindOfClass:[NSString class]] || [ext isKindOfClass:[NSDictionary class]] ||
            [ext isKindOfClass:[NSArray class]]) {
            d[@"extendInfo"] = ext;
        } else {
            d[@"extendInfo"] = @"";
        }
        return WARGCleanJSONString(d) ?: @"";
    } @catch (NSException *e) {
        WARGDiagLog(@"getSecInfo 兜底构造异常: %@", e.reason);
        return @"";
    }
}

static id WARGGetSecInfoInner(id self, SEL _cmd, id scene) {
    IMP origImp = gOrigGetSecInfo;
    WARGDiagLog(@"进入 getSecInfo hook: scene=%@ 原实现=%@", WARGTailObject(scene, 80), WARGImageOfIMP(origImp));
    id raw = origImp ? ((id (*)(id, SEL, id))origImp)(self, _cmd, scene) : nil;
    if (raw == nil) {
        BOOL hasScene = [scene isKindOfClass:[NSString class]] && [(NSString *)scene length] > 0;
        if (!hasScene) {
            WARGDiagLog(@"getSecInfo 原实现返回 nil（空场景）→ 返回空串");
            return @"";
        }
        NSString *fb = WARGFallbackSecInfo(scene);
        WARGDiagLog(@"getSecInfo 原实现返回 nil → 使用兜底净化结果(len=%lu): %@",
                    (unsigned long)fb.length, WARGTail(fb, 700));
        return fb;
    }
    if (![raw isKindOfClass:[NSString class]]) {
        WARGDiagLog(@"getSecInfo 原实现返回非字符串(%@) → 原样返回", NSStringFromClass([raw class]));
        return raw;
    }
    NSString *s = (NSString *)raw;
    if (s.length == 0) {
        BOOL hasScene = [scene isKindOfClass:[NSString class]] && [(NSString *)scene length] > 0;
        if (hasScene) {
            NSString *fb = WARGFallbackSecInfo(scene);
            WARGDiagLog(@"getSecInfo 原实现返回空串（非空场景）→ 使用兜底净化结果(len=%lu): %@",
                        (unsigned long)fb.length, WARGTail(fb, 700));
            return fb;
        }
        WARGDiagLog(@"getSecInfo 原实现返回空串 → 原样返回");
        return raw;
    }
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:[s dataUsingEncoding:NSUTF8StringEncoding]
                                             options:0 error:&err];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        WARGDiagLog(@"SecInfo 非 JSON，原样返回: %@", WARGTail(s, 500));
        return raw;
    }
    NSMutableDictionary *d = [(NSDictionary *)obj mutableCopy];
    for (NSString *k in @[@"jbModInPath", @"spModInPrc"]) {
        id v = d[k];
        if (!v) continue;
        NSMutableDictionary *sub = [v isKindOfClass:[NSDictionary class]]
            ? [(NSDictionary *)v mutableCopy] : [NSMutableDictionary dictionary];
        sub[@"count"] = @0;
        sub[@"mod"] = @[];
        d[k] = sub;
    }
    NSString *clean = WARGCleanJSONString(d);
    if (!clean) {
        WARGDiagLog(@"SecInfo 重新序列化失败: %@", err.localizedDescription);
        return raw;
    }
    WARGDiagLog(@"SecInfo 净化: 原=%@", WARGTail(s, 600));
    WARGDiagLog(@"SecInfo 净化: 后=%@", WARGTail(clean, 600));
    return clean;
}


// 重入保护：重挂后若覆盖者的实现把旧 IMP 当原实现回调，会形成 本函数→覆盖者→本函数 的环
static id WARGGetSecInfo(id self, SEL _cmd, id scene) {
    static __thread int busy = 0;
    if (busy > 0) {
        BOOL hasScene = [scene isKindOfClass:[NSString class]] && [(NSString *)scene length] > 0;
        WARGDiagLog(@"getSecInfo 检测到重入（原实现链成环）→ 直接返回兜底结果");
        return hasScene ? WARGFallbackSecInfo(scene) : @"";
    }
    busy++;
    id r = WARGGetSecInfoInner(self, _cmd, scene);
    busy--;
    return r;
}

static void WARGInstallSecInfoHooks(void) {
    Class cls = NSClassFromString(@"SecModuleManager");
    if (!cls) {
        WARGDiagLog(@"未找到类 SecModuleManager，跳过");
        return;
    }
    WARGInstall(YES, cls, NSSelectorFromString(@"getSecInfo:"), (IMP)WARGGetSecInfo, &gOrigGetSecInfo);
    SEL selJbMods = NSSelectorFromString(WARGJoin(@[@"get", @"Jail", @"break", @"SuspiciousModules"]));
    WARGInstall(YES, cls, selJbMods, (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"getSuspiciousProcessModules"), (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"getSuspiciousProcessModulesByDyld"), (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"getSupiciousModulesBySyscallWithProtection:maxCount:"),
                (IMP)WARGReturnEmptyArray2, NULL);
    // 扫描入口与结果缓存 getter 一并归零（对齐市面插件的覆盖面）：
    // doGetSecInfo 不再执行任何扫描；两个模块数组 getter、路径数组 getter、
    // 关键字数组 getter 全部返回空数组；扩展信息返回空串
    WARGInstall(YES, cls, NSSelectorFromString(@"doGetSecInfo"), (IMP)WARGVoidNoOp, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(WARGJoin(@[@"jail", @"break", @"Modules"])),
                (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"suspiciousModules"), (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(WARGJoin(@[@"jail", @"break", @"Paths"])),
                (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"suspiciousPathKeywords"), (IMP)WARGReturnEmptyArray, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"getSecExtendInfoWithScene:"),
                (IMP)WARGReturnEmptyStringArg, NULL);
}

// ============================================================================
// 3) SecDataReportUtil：拦截安全上报，并记录原本要上报的完整内容
// ============================================================================

static IMP gOrigDoReportInfo = NULL;
static IMP gOrigOnKindaNotify = NULL;

static void WARGOnKindaNotify(id self, SEL _cmd, id name, id value) {
    WARGDiagLog(@"收到安全上报通知 onKindaNotify: name=%@ value=%@",
                WARGTailObject(name, 160), WARGTailObject(value, 700));
    if (gOrigOnKindaNotify) {
        ((void (*)(id, SEL, id, id))gOrigOnKindaNotify)(self, _cmd, name, value);
    }
}

static void WARGDoReportInfo(id self, SEL _cmd, id reportData, id eventName) {
    if (gBlockSecReport) {
        WARGDiagLog(@"拦截安全上报 doReportInfo: event=%@ data=%@",
                    WARGTailObject(eventName, 200), WARGTailObject(reportData, 1400));
        return;
    }
    WARGDiagLog(@"放行安全上报 doReportInfo: event=%@ data=%@",
                WARGTailObject(eventName, 200), WARGTailObject(reportData, 800));
    if (gOrigDoReportInfo) {
        ((void (*)(id, SEL, id, id))gOrigDoReportInfo)(self, _cmd, reportData, eventName);
    }
}

static void WARGInstallSecReportHooks(void) {
    Class cls = NSClassFromString(@"SecDataReportUtil");
    if (!cls) {
        WARGDiagLog(@"未找到类 SecDataReportUtil，跳过");
        return;
    }
    WARGInstall(YES, cls, NSSelectorFromString(@"checkVpnConnect"), (IMP)WARGReturnNO, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"checkVoipCalling"), (IMP)WARGReturnNO, NULL);
    WARGInstall(YES, cls, NSSelectorFromString(@"checkScreenRecording"), (IMP)WARGReturnNO, NULL);
    WARGInstall(NO, cls, NSSelectorFromString(@"onKindaNotify:value:"), (IMP)WARGOnKindaNotify, &gOrigOnKindaNotify);
    WARGInstall(NO, cls, NSSelectorFromString(@"doReportInfo:eventName:"), (IMP)WARGDoReportInfo, &gOrigDoReportInfo);
}

// ============================================================================
// 4) ClientCheckMgr：服务端下发的三项检查
//    - ClientCheckConsistency（文件 MD5 校验）：直接拦截，仅记录请求内容
//    - ClientCheckHook（已加载镜像列表）：直接拦截 checkHook: / checkHookWithSeq:
//      （原始实现会读取 addImage: 缓存的镜像数组并 SHA1 上报，getImageList 过滤不到），
//      并在 addImage: 入口过滤掉注入镜像，保证缓存数组本身干净
//    - ClientCheckGetAppList（进程列表）：放行，但经 runningProcesses 去重 + 过滤
// ============================================================================

static IMP gOrigCheckConsistency = NULL;
static IMP gOrigCheckHook = NULL;
static IMP gOrigCheckHookWithSeq = NULL;
static IMP gOrigReportFileConsistency = NULL;
static IMP gOrigAddImage = NULL;
static IMP gOrigReportAppList = NULL;
static IMP gOrigRegisterAddImageBack = NULL;
static IMP gOrigGetImageList = NULL;
static IMP gOrigRunningProcesses = NULL;
static IMP gOrigOnGetNewXmlMsg = NULL;

static NSString *WARGSelfImagePath(void) {
    static NSString *p = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Dl_info di;
        if (dladdr((const void *)&WARGDoReportInfo, &di) && di.dli_fname) {
            p = [NSString stringWithUTF8String:di.dli_fname];
        }
        if (!p) p = @"";
    });
    return p;
}

static NSArray<NSString *> *WARGSuspiciousKeywords(void) {
    return @[@"tweak", @"substrate", @"cydia", @"dopamine", @"ellekit", @"frida",
             @"libhooker", @"hooker", @"inject", @"riskgard", @"wechatai", @"/var/jb/"];
}

static BOOL WARGIsSuspiciousImagePath(NSString *p) {
    if (!p.length) return NO;
    NSString *low = p.lowercaseString;
    static NSString *selfName = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *sp = WARGSelfImagePath();
        selfName = sp.lastPathComponent.lowercaseString ?: @"";
    });
    if (selfName.length && [low.lastPathComponent isEqualToString:selfName]) return YES;
    for (NSString *k in WARGSuspiciousKeywords()) {
        if ([low containsString:k]) return YES;
    }
    NSString *own = WARGSelfImagePath();
    if (own.length && [own isEqualToString:p]) return YES;
    return NO;
}

static id WARGGetImageList(id self, SEL _cmd) {
    id raw = gOrigGetImageList ? ((id (*)(id, SEL))gOrigGetImageList)(self, _cmd) : nil;
    if (![raw isKindOfClass:[NSArray class]]) return raw;
    NSArray *arr = (NSArray *)raw;
    NSMutableArray *keep = [NSMutableArray arrayWithCapacity:arr.count];
    NSMutableArray *dropped = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (id it in arr) {
        if (![it isKindOfClass:[NSString class]]) {
            [keep addObject:it];
            continue;
        }
        NSString *p = (NSString *)it;
        if ([seen containsObject:p]) continue;
        [seen addObject:p];
        if (WARGIsSuspiciousImagePath(p)) {
            [dropped addObject:p];
            continue;
        }
        [keep addObject:p];
    }
    if (dropped.count) {
        WARGDiagLog(@"镜像列表过滤: 原%lu 保留%lu 移除%lu 例=%@",
                    (unsigned long)arr.count, (unsigned long)keep.count, (unsigned long)dropped.count,
                    WARGTail([dropped componentsJoinedByString:@" | "], 700));
    }
    return keep;
}

static id WARGRunningProcesses(id self, SEL _cmd) {
    id raw = gOrigRunningProcesses ? ((id (*)(id, SEL))gOrigRunningProcesses)(self, _cmd) : nil;
    if (![raw isKindOfClass:[NSArray class]]) return raw;
    NSArray *arr = (NSArray *)raw;
    NSMutableArray *keep = [NSMutableArray arrayWithCapacity:arr.count];
    NSMutableArray *dropped = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSArray *procBad = @[@"frida", @"cydia", @"sileo", @"zebra", @"substrate", @"tweak",
                         @"dopamine", @"ellekit", @"filza", @"openssh", @"sshd", @"riskgard"];
    for (id it in arr) {
        if (![it isKindOfClass:[NSString class]]) {
            [keep addObject:it];
            continue;
        }
        NSString *name = (NSString *)it;
        NSString *low = name.lowercaseString;
        BOOL bad = NO;
        for (NSString *k in procBad) {
            if ([low containsString:k]) { bad = YES; break; }
        }
        if (bad) {
            [dropped addObject:name];
            continue;
        }
        if ([seen containsObject:name]) {
            [dropped addObject:[name stringByAppendingString:@"(重复)"]];
            continue;
        }
        [seen addObject:name];
        [keep addObject:name];
    }
    if (dropped.count) {
        WARGDiagLog(@"进程列表净化: 原%lu 保留%lu 移除=%@",
                    (unsigned long)arr.count, (unsigned long)keep.count,
                    WARGTail([dropped componentsJoinedByString:@","], 400));
    }
    return keep;
}

static void WARGOnGetNewXmlMsg(id self, SEL _cmd, void *a1, id a2, id wrap) {
    NSString *content = nil;
    @try {
        SEL sel = NSSelectorFromString(@"m_nsContent");
        if (wrap && [wrap respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(wrap, sel);
            if ([v isKindOfClass:[NSString class]]) content = (NSString *)v;
        }
    } @catch (NSException *e) {}
    WARGDiagLog(@"收到 XML 分发 OnGetNewXmlMsg: type=%@ content=%@",
                WARGTailObject(a2, 120), WARGTailObject(content, 900));
    if (gOrigOnGetNewXmlMsg) {
        ((void (*)(id, SEL, void *, id, id))gOrigOnGetNewXmlMsg)(self, _cmd, a1, a2, wrap);
    }
}

static void WARGCheckConsistency(id self, SEL _cmd, id content) {
    if (!gBlockConsistency) {
        WARGDiagLog(@"放行文件一致性校验: %@", WARGTailObject(content, 800));
        if (gOrigCheckConsistency) {
            ((void (*)(id, SEL, id))gOrigCheckConsistency)(self, _cmd, content);
        }
        return;
    }
    WARGDiagLog(@"拦截文件一致性校验(ClientCheckConsistency): %@", WARGTailObject(content, 1600));
}

static void WARGCheckHook(id self, SEL _cmd, id content) {
    // 8.0.81 静态分析：checkHook: 会把 sysmsg 里的 seq 交给 checkHookWithSeq:，
    // 而 checkHookWithSeq: 直接读取 addImage: 在 dyld 回调里缓存下来的原始镜像数组
    // （不经过 getImageList），拼接成 fileList + SHA1 后通过 InsertOplog 上报。
    // 我们 hook 的 getImageList 过滤不到这条路径，所以这里必须整条链路拦截。
    if (gBlockClientCheck) {
        WARGDiagLog(@"拦截镜像检查(ClientCheckHook): %@", WARGTailObject(content, 1400));
        return;
    }
    WARGDiagLog(@"放行镜像检查(ClientCheckHook): %@", WARGTailObject(content, 1400));
    if (gOrigCheckHook) {
        ((void (*)(id, SEL, id))gOrigCheckHook)(self, _cmd, content);
    }
}

static void WARGCheckHookWithSeq(id self, SEL _cmd, id seq) {
    if (gBlockClientCheck) {
        WARGDiagLog(@"拦截镜像检查(checkHookWithSeq): seq=%@", WARGTailObject(seq, 120));
        return;
    }
    WARGDiagLog(@"放行镜像检查(checkHookWithSeq): seq=%@", WARGTailObject(seq, 120));
    if (gOrigCheckHookWithSeq) {
        ((void (*)(id, SEL, id))gOrigCheckHookWithSeq)(self, _cmd, seq);
    }
}

static void WARGAddImage(id self, SEL _cmd, const void *arg) {
    // addImage: 参数是 const char *（dyld 镜像路径），但也做成文本形态防御，
    // 只处理以 '/' 开头的 C 字符串，避免误伤其它入参。
    const char *cs = (const char *)arg;
    if (arg && ((uintptr_t)arg & 1) == 0 && cs && cs[0] == '/') {
        NSString *p = [NSString stringWithUTF8String:cs];
        if (p && gBlockClientCheck && WARGIsSuspiciousImagePath(p)) {
            WARGDiagLog(@"addImage 过滤注入镜像: %@", WARGTail(p, 300));
            return;
        }
    }
    if (gOrigAddImage) {
        ((void (*)(id, SEL, const void *))gOrigAddImage)(self, _cmd, arg);
    }
}

static void WARGReportFileConsistency(id self, SEL _cmd, id content, id fileName, id offset, id bufferSize, id seq) {
    if (!gBlockConsistency) {
        WARGDiagLog(@"放行文件一致性上报: file=%@ offset=%@ size=%@ seq=%@",
                    WARGTailObject(fileName, 300), WARGTailObject(offset, 40),
                    WARGTailObject(bufferSize, 40), WARGTailObject(seq, 40));
        if (gOrigReportFileConsistency) {
            ((void (*)(id, SEL, id, id, id, id, id))gOrigReportFileConsistency)(self, _cmd, content, fileName, offset, bufferSize, seq);
        }
        return;
    }
    WARGDiagLog(@"拦截文件一致性上报(reportFileConsistency): file=%@ offset=%@ size=%@ seq=%@",
                WARGTailObject(fileName, 300), WARGTailObject(offset, 40),
                WARGTailObject(bufferSize, 40), WARGTailObject(seq, 40));
}

static void WARGReportAppList(id self, SEL _cmd, id content) {
    WARGDiagLog(@"放行进程检查(ClientCheckGetAppList，列表已净化): %@", WARGTailObject(content, 1000));
    if (gOrigReportAppList) {
        ((void (*)(id, SEL, id))gOrigReportAppList)(self, _cmd, content);
    }
}

// 原实现会在认证成功后用 dyld 遍历镜像并逐条 addImage: 缓存，同时注册 dyld 新增镜像回调。
// 拦截后缓存数组始终为空，即使后续检查绕过了 checkHook:/checkHookWithSeq: 也拿不到注入路径。
static void WARGRegisterAddImageCallBack(id self, SEL _cmd) {
    if (gBlockClientCheck) {
        WARGDiagLog(@"拦截镜像回调注册(registerAddImageCallBack): 不再缓存镜像列表");
        return;
    }
    WARGDiagLog(@"放行镜像回调注册(registerAddImageCallBack)");
    if (gOrigRegisterAddImageBack) {
        ((void (*)(id, SEL))gOrigRegisterAddImageBack)(self, _cmd);
    }
}

static void WARGInstallClientCheckHooks(void) {
    Class cls = NSClassFromString(@"ClientCheckMgr");
    if (!cls) {
        WARGDiagLog(@"未找到类 ClientCheckMgr，跳过");
        return;
    }
    WARGInstall(NO, cls, NSSelectorFromString(@"OnGetNewXmlMsg:Type:MsgWrap:"), (IMP)WARGOnGetNewXmlMsg, &gOrigOnGetNewXmlMsg);
    WARGInstall(NO, cls, NSSelectorFromString(@"checkConsistency:"), (IMP)WARGCheckConsistency, &gOrigCheckConsistency);
    WARGInstall(NO, cls, NSSelectorFromString(@"checkHook:"), (IMP)WARGCheckHook, &gOrigCheckHook);
    WARGInstall(NO, cls, NSSelectorFromString(@"checkHookWithSeq:"), (IMP)WARGCheckHookWithSeq, &gOrigCheckHookWithSeq);
    WARGInstall(NO, cls, NSSelectorFromString(@"reportFileConsistency:fileName:offset:bufferSize:seq:"),
                (IMP)WARGReportFileConsistency, &gOrigReportFileConsistency);
    WARGInstall(NO, cls, NSSelectorFromString(@"addImage:"), (IMP)WARGAddImage, &gOrigAddImage);
    WARGInstall(NO, cls, NSSelectorFromString(@"reportAppList:"), (IMP)WARGReportAppList, &gOrigReportAppList);
    WARGInstall(NO, cls, NSSelectorFromString(@"getImageList"), (IMP)WARGGetImageList, &gOrigGetImageList);
    WARGInstall(NO, cls, NSSelectorFromString(@"runningProcesses"), (IMP)WARGRunningProcesses, &gOrigRunningProcesses);
    WARGInstall(NO, cls, NSSelectorFromString(@"registerAddImageCallBack"),
                (IMP)WARGRegisterAddImageCallBack, &gOrigRegisterAddImageBack);
}

// ============================================================================
// 5) DeviceInfo：deviceXml 字段伪装
//    原格式：<softtype><k3>系统版本</k3><k9>机型</k9><k10>CPU</k10><k19>IDFV</k19>
//    <k20>IDFA</k20><k22>运营商</k22><k33>显示名</k33><k47>网络</k47><k50>越狱标志</k50>
//    <k51>bundleId</k51><k54>平台</k54><k61>常量</k61></softtype>
// ============================================================================

static IMP gOrigDeviceXml = NULL;

static NSString *WARGReplaceTag(NSString *xml, NSString *tag, NSString *val) {
    if (!xml.length || !tag.length || !val) return xml;
    NSString *open = [NSString stringWithFormat:@"<%@>", tag];
    NSString *close = [NSString stringWithFormat:@"</%@>", tag];
    NSRange r1 = [xml rangeOfString:open];
    if (r1.location == NSNotFound) return xml;
    NSUInteger from = NSMaxRange(r1);
    NSRange r2 = [xml rangeOfString:close options:0 range:NSMakeRange(from, xml.length - from)];
    if (r2.location == NSNotFound) return xml;
    NSString *rep = [NSString stringWithFormat:@"%@%@%@", open, val, close];
    return [xml stringByReplacingCharactersInRange:NSMakeRange(r1.location, NSMaxRange(r2) - r1.location)
                                          withString:rep];
}

static NSString *WARGDeviceXml(id self, SEL _cmd) {
    NSString *orig = gOrigDeviceXml ? ((NSString *(*)(id, SEL))gOrigDeviceXml)(self, _cmd) : nil;
    if (![orig isKindOfClass:[NSString class]] || orig.length == 0) return orig;
    NSString *out = orig;
    if (gSpoofDeviceXml) {
        out = WARGReplaceTag(out, @"k50", @"0");
        out = WARGReplaceTag(out, @"k51", gFakeBundleId);
        out = WARGReplaceTag(out, @"k33", gFakeDisplayName);
    }
    static NSString *lastLogged = nil;
    @synchronized (self) {
        if (![out isEqualToString:lastLogged]) {
            lastLogged = [out copy];
            WARGDiagLog(@"deviceXml 原值: %@", WARGTail(orig, 700));
            WARGDiagLog(@"deviceXml 伪装后: %@", WARGTail(out, 700));
        }
    }
    return out;
}

static void WARGInstallDeviceHooks(void) {
    Class cls = NSClassFromString(@"DeviceInfo");
    if (!cls) {
        WARGDiagLog(@"未找到类 DeviceInfo，跳过");
        return;
    }
    WARGInstall(YES, cls, NSSelectorFromString(@"deviceXml"), (IMP)WARGDeviceXml, &gOrigDeviceXml);
    WARGInstall(YES, cls, NSSelectorFromString(@"isInSimulator"), (IMP)WARGReturnNO, NULL);
}

// ============================================================================
// 6) CAppUtil：生产签名标记（影响 VOIP token 注册等）
// ============================================================================

static IMP gOrigProductionSignature = NULL;

static BOOL WARGProductionSignature(id self, SEL _cmd) {
    if (gFakeProductionSignature) return YES;
    return gOrigProductionSignature ? ((BOOL (*)(id, SEL))gOrigProductionSignature)(self, _cmd) : NO;
}

static void WARGInstallAppUtilHooks(void) {
    Class cls = NSClassFromString(@"CAppUtil");
    if (!cls) {
        WARGDiagLog(@"未找到类 CAppUtil，跳过");
        return;
    }
    WARGInstall(YES, cls, NSSelectorFromString(@"isProductionSignature"),
                (IMP)WARGProductionSignature, &gOrigProductionSignature);
}

// ============================================================================
// 7) NSBundle：运行时伪装主包 bundleId / 显示名（仅主包，其他 bundle 原样）
//    注意：只影响进程内通过 NSBundle 读取到的值，不会修改安装包 Info.plist
// ============================================================================

static IMP gOrigBundleIdentifier = NULL;
static IMP gOrigObjectForInfoKey = NULL;

static id WARGBundleIdentifier(id self, SEL _cmd) {
    if (gSpoofBundleId && self == [NSBundle mainBundle]) return gFakeBundleId;
    return gOrigBundleIdentifier ? ((id (*)(id, SEL))gOrigBundleIdentifier)(self, _cmd) : nil;
}

static id WARGObjectForInfoDictionaryKey(id self, SEL _cmd, id key) {
    if (gSpoofBundleId && self == [NSBundle mainBundle] && [key isKindOfClass:[NSString class]]) {
        NSString *k = (NSString *)key;
        if ([k isEqualToString:@"CFBundleIdentifier"]) return gFakeBundleId;
        if ([k isEqualToString:@"CFBundleDisplayName"]) return gFakeDisplayName;
    }
    return gOrigObjectForInfoKey ? ((id (*)(id, SEL, id))gOrigObjectForInfoKey)(self, _cmd, key) : nil;
}

static void WARGInstallBundleHooks(void) {
    if (!gSpoofBundleId) {
        WARGDiagLog(@"spoofBundleId=0，跳过 NSBundle 伪装");
        return;
    }
    NSBundle *main = [NSBundle mainBundle];
    Class bcls = object_getClass(main);
    if (!bcls) {
        WARGDiagLog(@"未获取到主包 NSBundle 类，跳过");
        return;
    }
    WARGDiagLog(@"主包 NSBundle 实际类: %@", NSStringFromClass(bcls));
    WARGInstall(NO, bcls, @selector(bundleIdentifier), (IMP)WARGBundleIdentifier, &gOrigBundleIdentifier);
    WARGInstall(NO, bcls, @selector(objectForInfoDictionaryKey:),
                (IMP)WARGObjectForInfoDictionaryKey, &gOrigObjectForInfoKey);
}

// ============================================================================
// 8) 支付侧恒等判断：TouchID 可用性的越狱前置条件、IAP 越狱插件购买拦截
//    两者都只是转调越狱检测类，这里再做一层直接兜底（防未来版本改写实现）
// ============================================================================

static void WARGInstallPayHooks(void) {
    Class tid = NSClassFromString(@"WCPayTouchIDAuthHelper");
    if (tid) {
        WARGInstall(YES, tid, NSSelectorFromString(WARGJoin(@[@"isDevice", @"Jail", @"Break"])),
                    (IMP)WARGReturnNO, NULL);
    } else {
        WARGDiagLog(@"未找到类 WCPayTouchIDAuthHelper，跳过");
    }
    Class iap = NSClassFromString(@"iAPMgr");
    if (iap) {
        WARGInstall(NO, iap,
                    NSSelectorFromString(WARGJoin(@[@"cannotPurchaseDueto", @"Jail", @"break", @"Plugin:"])),
                    (IMP)WARGReturnNOWithArg, NULL);
    } else {
        WARGDiagLog(@"未找到类 iAPMgr，跳过");
    }
}

// ============================================================================
// 9) MMClientCacheManager：GOGWCS 上报链（旧包所有插件都未覆盖的共同盲区）
//    - reportExtInfo:          服务端 ClientCheckGetExtInfo 下发的环境/蜂窝信息回传
//    - doSSReport: / doSSReport:isBasic: / doSSReportForPayCheckoutCounter
//                              登录、注册、支付场景的样本上报（doSSReport: 内部尾调 isBasic 版）
//    - doDReport               设备维度的周期上报
//    - onManulLoginOK / onNewRegOK / onKindaNotify:value: 仅透传记日志，便于观察触发点
//    注意：doSSReport:isBasic: 首参可能是打标常量（如 0x203f0003）而非对象，
//    日志里只按指针值打印，绝不对它做任何消息发送。
// ============================================================================

static IMP gOrigGogReportExtInfo = NULL;
static IMP gOrigGogDoSSReport = NULL;
static IMP gOrigGogDoSSReportIsBasic = NULL;
static IMP gOrigGogDoDReport = NULL;
static IMP gOrigGogSSPayCounter = NULL;
static IMP gOrigGogOnKindaNotify = NULL;
static IMP gOrigGogOnManulLoginOK = NULL;
static IMP gOrigGogOnNewRegOK = NULL;

static void WARGGogReportExtInfo(id self, SEL _cmd, id content) {
    if (gBlockGogwcs) {
        WARGDiagLog(@"拦截 GOGWCS 环境信息上报(reportExtInfo): %@", WARGTailObject(content, 1200));
        return;
    }
    WARGDiagLog(@"放行 GOGWCS 环境信息上报(reportExtInfo): %@", WARGTailObject(content, 800));
    if (gOrigGogReportExtInfo) {
        ((void (*)(id, SEL, id))gOrigGogReportExtInfo)(self, _cmd, content);
    }
}

static void WARGGogDoSSReport(id self, SEL _cmd, uintptr_t arg) {
    if (gBlockGogwcs) {
        WARGDiagLog(@"拦截 GOGWCS 样本上报(doSSReport): arg=0x%lx", (unsigned long)arg);
        return;
    }
    WARGDiagLog(@"放行 GOGWCS 样本上报(doSSReport): arg=0x%lx", (unsigned long)arg);
    if (gOrigGogDoSSReport) {
        ((void (*)(id, SEL, uintptr_t))gOrigGogDoSSReport)(self, _cmd, arg);
    }
}

static void WARGGogDoSSReportIsBasic(id self, SEL _cmd, uintptr_t arg, BOOL isBasic) {
    if (gBlockGogwcs) {
        WARGDiagLog(@"拦截 GOGWCS 上报(doSSReport:isBasic:): arg=0x%lx isBasic=%d",
                    (unsigned long)arg, isBasic);
        return;
    }
    WARGDiagLog(@"放行 GOGWCS 上报(doSSReport:isBasic:): arg=0x%lx isBasic=%d",
                (unsigned long)arg, isBasic);
    if (gOrigGogDoSSReportIsBasic) {
        ((void (*)(id, SEL, uintptr_t, BOOL))gOrigGogDoSSReportIsBasic)(self, _cmd, arg, isBasic);
    }
}

static void WARGGogDoDReport(id self, SEL _cmd) {
    if (gBlockGogwcs) {
        WARGDiagLog(@"拦截 GOGWCS 设备上报(doDReport)");
        return;
    }
    WARGDiagLog(@"放行 GOGWCS 设备上报(doDReport)");
    if (gOrigGogDoDReport) {
        ((void (*)(id, SEL))gOrigGogDoDReport)(self, _cmd);
    }
}

static void WARGGogSSPayCounter(id self, SEL _cmd) {
    if (gBlockGogwcs) {
        WARGDiagLog(@"拦截 GOGWCS 支付计数上报(doSSReportForPayCheckoutCounter)");
        return;
    }
    WARGDiagLog(@"放行 GOGWCS 支付计数上报(doSSReportForPayCheckoutCounter)");
    if (gOrigGogSSPayCounter) {
        ((void (*)(id, SEL))gOrigGogSSPayCounter)(self, _cmd);
    }
}

static void WARGGogOnKindaNotify(id self, SEL _cmd, id name, id value) {
    WARGDiagLog(@"收到 GOGWCS 通知 onKindaNotify: name=%@ value=%@",
                WARGTailObject(name, 160), WARGTailObject(value, 500));
    if (gOrigGogOnKindaNotify) {
        ((void (*)(id, SEL, id, id))gOrigGogOnKindaNotify)(self, _cmd, name, value);
    }
}

static void WARGGogOnManulLoginOK(id self, SEL _cmd) {
    WARGDiagLog(@"GOGWCS 手动登录事件(onManulLoginOK)");
    if (gOrigGogOnManulLoginOK) {
        ((void (*)(id, SEL))gOrigGogOnManulLoginOK)(self, _cmd);
    }
}

static void WARGGogOnNewRegOK(id self, SEL _cmd) {
    WARGDiagLog(@"GOGWCS 新注册事件(onNewRegOK)");
    if (gOrigGogOnNewRegOK) {
        ((void (*)(id, SEL))gOrigGogOnNewRegOK)(self, _cmd);
    }
}

static void WARGInstallGogwcsHooks(void) {
    Class cls = NSClassFromString(@"MMClientCacheManager");
    if (!cls) {
        WARGDiagLog(@"未找到类 MMClientCacheManager，跳过");
        return;
    }
    WARGInstall(NO, cls, NSSelectorFromString(@"reportExtInfo:"), (IMP)WARGGogReportExtInfo, &gOrigGogReportExtInfo);
    WARGInstall(NO, cls, NSSelectorFromString(@"doSSReport:"), (IMP)WARGGogDoSSReport, &gOrigGogDoSSReport);
    WARGInstall(NO, cls, NSSelectorFromString(@"doSSReport:isBasic:"), (IMP)WARGGogDoSSReportIsBasic, &gOrigGogDoSSReportIsBasic);
    WARGInstall(NO, cls, NSSelectorFromString(@"doDReport"), (IMP)WARGGogDoDReport, &gOrigGogDoDReport);
    WARGInstall(NO, cls, NSSelectorFromString(@"doSSReportForPayCheckoutCounter"), (IMP)WARGGogSSPayCounter, &gOrigGogSSPayCounter);
    WARGInstall(NO, cls, NSSelectorFromString(@"onKindaNotify:value:"), (IMP)WARGGogOnKindaNotify, &gOrigGogOnKindaNotify);
    WARGInstall(NO, cls, NSSelectorFromString(@"onManulLoginOK"), (IMP)WARGGogOnManulLoginOK, &gOrigGogOnManulLoginOK);
    WARGInstall(NO, cls, NSSelectorFromString(@"onNewRegOK"), (IMP)WARGGogOnNewRegOK, &gOrigGogOnNewRegOK);
}

// ============================================================================
// 10) WCTuringMgr：Turing / tcheck 人机校验记录上报 —— 仅观测（透传不拦截）
//     - reportHumenRecord / reportOwnerRecord：读 com.tencent.xin.tcheck 的 lrts 时间闸门
//       （隔 0x3840 秒才报一次），带 idfv/UUID 调 CGI 的人机记录上报
//     - onServiceInit / onAuthOK：turing 服务生命周期节点
//     它不是越狱检测项，直接拦截可能让服务端人机校验记录缺失反而异常，
//     所以这里只记日志、原样调用原实现（返回值也原样带回）。
// ============================================================================

static IMP gOrigTuringOnServiceInit = NULL;
static IMP gOrigTuringOnAuthOK = NULL;
static IMP gOrigTuringReportHumen = NULL;
static IMP gOrigTuringReportOwner = NULL;

static uintptr_t WARTuringOnServiceInit(id self, SEL _cmd) {
    WARGDiagLog(@"WCTuring 观测: onServiceInit 触发（仅记录，透传）");
    uintptr_t r = 0;
    if (gOrigTuringOnServiceInit) {
        r = ((uintptr_t (*)(id, SEL))gOrigTuringOnServiceInit)(self, _cmd);
    }
    return r;
}

static uintptr_t WARTuringOnAuthOK(id self, SEL _cmd) {
    WARGDiagLog(@"WCTuring 观测: onAuthOK 触发（仅记录，透传）");
    uintptr_t r = 0;
    if (gOrigTuringOnAuthOK) {
        r = ((uintptr_t (*)(id, SEL))gOrigTuringOnAuthOK)(self, _cmd);
    }
    return r;
}

static uintptr_t WARTuringReportHumen(id self, SEL _cmd) {
    WARGDiagLog(@"WCTuring 观测: reportHumenRecord 触发（仅记录，透传不拦截）");
    uintptr_t r = 0;
    if (gOrigTuringReportHumen) {
        r = ((uintptr_t (*)(id, SEL))gOrigTuringReportHumen)(self, _cmd);
    }
    return r;
}

static uintptr_t WARTuringReportOwner(id self, SEL _cmd) {
    WARGDiagLog(@"WCTuring 观测: reportOwnerRecord 触发（仅记录，透传不拦截）");
    uintptr_t r = 0;
    if (gOrigTuringReportOwner) {
        r = ((uintptr_t (*)(id, SEL))gOrigTuringReportOwner)(self, _cmd);
    }
    return r;
}

static void WARGInstallTuringHooks(void) {
    Class cls = NSClassFromString(@"WCTuringMgr");
    if (!cls) {
        WARGDiagLog(@"未找到类 WCTuringMgr，跳过");
        return;
    }
    WARGInstall(NO, cls, NSSelectorFromString(@"onServiceInit"), (IMP)WARTuringOnServiceInit, &gOrigTuringOnServiceInit);
    WARGInstall(NO, cls, NSSelectorFromString(@"onAuthOK"), (IMP)WARTuringOnAuthOK, &gOrigTuringOnAuthOK);
    WARGInstall(NO, cls, NSSelectorFromString(@"reportHumenRecord"), (IMP)WARTuringReportHumen, &gOrigTuringReportHumen);
    WARGInstall(NO, cls, NSSelectorFromString(@"reportOwnerRecord"), (IMP)WARTuringReportOwner, &gOrigTuringReportOwner);
}

// ============================================================================
// 启动自检：延迟调用一次（已 hook 的）+[SecModuleManager getSecInfo:]，// 验证净化逻辑生效，同时确认环境扫描返回为空；不依赖支付/上报事件触发
// ============================================================================

static void WARGRunSelfTest(void) {
    // ① getSecInfo：当前实现归属 + 净化/兜底输出
    @try {
        Class sec = NSClassFromString(@"SecModuleManager");
        SEL sel = NSSelectorFromString(@"getSecInfo:");
        if (sec && [sec respondsToSelector:sel]) {
            Method m = class_getClassMethod(sec, sel);
            IMP cur = m ? method_getImplementation(m) : NULL;
            WARGDiagLog(@"自检 getSecInfo 当前实现=%@ 本插件=%p 原实现=%p",
                        WARGImageOfIMP(cur), (void *)WARGGetSecInfo, (void *)gOrigGetSecInfo);
            if (cur == (IMP)WARGGetSecInfo) {
                id r = ((id (*)(id, SEL, id))objc_msgSend)((id)sec, sel, @"warg_selftest");
                WARGDiagLog(@"自检 getSecInfo 返回: %@", WARGTailObject(r, 700));
            } else {
                WARGDiagLog(@"自检 getSecInfo 跳过调用：当前实现不是本插件");
            }
        } else {
            WARGDiagLog(@"自检 getSecInfo 跳过：类或方法不存在");
        }
    } @catch (NSException *e) {
        WARGDiagLog(@"自检 getSecInfo 异常: %@", e.reason);
    }

    // ② 环境开关类：应全部返回 0 / 1
    @try {
        Class rpt = NSClassFromString(@"SecDataReportUtil");
        if (rpt) {
            BOOL vpn = ((BOOL (*)(id, SEL))objc_msgSend)((id)rpt, NSSelectorFromString(@"checkVpnConnect"));
            BOOL voip = ((BOOL (*)(id, SEL))objc_msgSend)((id)rpt, NSSelectorFromString(@"checkVoipCalling"));
            BOOL scr = ((BOOL (*)(id, SEL))objc_msgSend)((id)rpt, NSSelectorFromString(@"checkScreenRecording"));
            WARGDiagLog(@"自检 安全开关返回值: vpn=%d voip=%d screen=%d（期望 0/0/0）", vpn, voip, scr);
        }
        Class appu = NSClassFromString(@"CAppUtil");
        SEL prodSel = NSSelectorFromString(@"isProductionSignature");
        if (appu && [appu respondsToSelector:prodSel]) {
            BOOL prod = ((BOOL (*)(id, SEL))objc_msgSend)((id)appu, prodSel);
            WARGDiagLog(@"自检 isProductionSignature=%d（期望 1）", prod);
        }
    } @catch (NSException *e) {
        WARGDiagLog(@"自检 安全开关异常: %@", e.reason);
    }

    // ③ 拦截类探针：直接调用被本插件拦截的方法，验证拦截路径生效且不会发网络请求
    @try {
        if (gBlockSecReport) {
            Class rpt = NSClassFromString(@"SecDataReportUtil");
            SEL dosel = NSSelectorFromString(@"doReportInfo:eventName:");
            Method m = rpt ? class_getInstanceMethod(rpt, dosel) : NULL;
            IMP cur = m ? method_getImplementation(m) : NULL;
            if (rpt && cur == (IMP)WARGDoReportInfo) {
                id inst = ((id (*)(id, SEL))objc_msgSend)((id)rpt, NSSelectorFromString(@"alloc"));
                ((void (*)(id, SEL, id, id))objc_msgSend)(inst, dosel, @"warg_selftest_payload", @"warg_selftest_event");
                WARGDiagLog(@"自检 doReportInfo 拦截探针已执行（本插件拦截，不联网）");
            } else {
                WARGDiagLog(@"自检 doReportInfo 跳过：当前实现=%@", WARGImageOfIMP(cur));
            }
        }
        if (gBlockConsistency) {
            Class ccm = NSClassFromString(@"ClientCheckMgr");
            SEL csel = NSSelectorFromString(@"checkConsistency:");
            Method m = ccm ? class_getInstanceMethod(ccm, csel) : NULL;
            IMP cur = m ? method_getImplementation(m) : NULL;
            if (ccm && cur == (IMP)WARGCheckConsistency) {
                id inst = ((id (*)(id, SEL))objc_msgSend)((id)ccm, NSSelectorFromString(@"alloc"));
                ((void (*)(id, SEL, id))objc_msgSend)(inst, csel, @"warg_selftest_clientcheck");
                WARGDiagLog(@"自检 checkConsistency 拦截探针已执行");
            } else {
                WARGDiagLog(@"自检 checkConsistency 跳过：当前实现=%@", WARGImageOfIMP(cur));
            }
        }
        if (gBlockClientCheck) {
            Class ccm = NSClassFromString(@"ClientCheckMgr");
            SEL hsel = NSSelectorFromString(@"checkHook:");
            Method m = ccm ? class_getInstanceMethod(ccm, hsel) : NULL;
            IMP cur = m ? method_getImplementation(m) : NULL;
            if (ccm && cur == (IMP)WARGCheckHook) {
                id inst = ((id (*)(id, SEL))objc_msgSend)((id)ccm, NSSelectorFromString(@"alloc"));
                ((void (*)(id, SEL, id))objc_msgSend)(inst, hsel, @"warg_selftest_hook");
                WARGDiagLog(@"自检 checkHook 拦截探针已执行（本插件拦截，不上报镜像列表）");
            } else {
                WARGDiagLog(@"自检 checkHook 跳过：当前实现=%@", WARGImageOfIMP(cur));
            }
        }
    } @catch (NSException *e) {
        WARGDiagLog(@"自检 拦截探针异常: %@", e.reason);
    }

    // ④ 环境扫描结果 getter 归零 / 支付侧越狱标志
    @try {
        Class sec = NSClassFromString(@"SecModuleManager");
        if (sec) {
            SEL s1 = NSSelectorFromString(WARGJoin(@[@"jail", @"break", @"Modules"]));
            SEL s2 = NSSelectorFromString(@"suspiciousModules");
            SEL s3 = NSSelectorFromString(WARGJoin(@[@"jail", @"break", @"Paths"]));
            SEL s4 = NSSelectorFromString(@"suspiciousPathKeywords");
            NSUInteger c1 = [sec respondsToSelector:s1] ? [((id (*)(id, SEL))objc_msgSend)((id)sec, s1) count] : 0;
            NSUInteger c2 = [sec respondsToSelector:s2] ? [((id (*)(id, SEL))objc_msgSend)((id)sec, s2) count] : 0;
            NSUInteger c3 = [sec respondsToSelector:s3] ? [((id (*)(id, SEL))objc_msgSend)((id)sec, s3) count] : 0;
            NSUInteger c4 = [sec respondsToSelector:s4] ? [((id (*)(id, SEL))objc_msgSend)((id)sec, s4) count] : 0;
            WARGDiagLog(@"自检 SecModule 空数组探针: mods=%lu/%lu paths=%lu/%lu（期望 0/0/0/0）",
                        (unsigned long)c1, (unsigned long)c2, (unsigned long)c3, (unsigned long)c4);
        }
        Class tid = NSClassFromString(@"WCPayTouchIDAuthHelper");
        SEL jbSel = NSSelectorFromString(WARGJoin(@[@"isDevice", @"Jail", @"Break"]));
        if (tid && [tid respondsToSelector:jbSel]) {
            BOOL jb = ((BOOL (*)(id, SEL))objc_msgSend)((id)tid, jbSel);
            WARGDiagLog(@"自检 TouchID 越狱标志=%d（期望 0）", jb);
        }
    } @catch (NSException *e) {
        WARGDiagLog(@"自检 SecModule/Pay 探针异常: %@", e.reason);
    }

    // ⑤ GOGWCS 拦截探针
    @try {
        Class gog = NSClassFromString(@"MMClientCacheManager");
        SEL ssel = NSSelectorFromString(@"doSSReport:isBasic:");
        Method m = gog ? class_getInstanceMethod(gog, ssel) : NULL;
        IMP cur = m ? method_getImplementation(m) : NULL;
        if (gog && cur == (IMP)WARGGogDoSSReportIsBasic) {
            id inst = ((id (*)(id, SEL))objc_msgSend)((id)gog, NSSelectorFromString(@"alloc"));
            ((void (*)(id, SEL, uintptr_t, BOOL))objc_msgSend)(inst, ssel, (uintptr_t)0x203f0003UL, YES);
            WARGDiagLog(@"自检 GOGWCS 拦截探针已执行");
        } else {
            WARGDiagLog(@"自检 GOGWCS 跳过：当前实现=%@", WARGImageOfIMP(cur));
        }
    } @catch (NSException *e) {
        WARGDiagLog(@"自检 GOGWCS 探针异常: %@", e.reason);
    }

    // ⑥ Turing 观测钩子是否在位
    @try {
        Class tm = NSClassFromString(@"WCTuringMgr");
        int n = 0;
        if (tm) {
            IMP reps[4] = {(IMP)WARTuringOnServiceInit, (IMP)WARTuringOnAuthOK,
                           (IMP)WARTuringReportHumen, (IMP)WARTuringReportOwner};
            SEL sels[4] = {NSSelectorFromString(@"onServiceInit"), NSSelectorFromString(@"onAuthOK"),
                           NSSelectorFromString(@"reportHumenRecord"), NSSelectorFromString(@"reportOwnerRecord")};
            for (int i = 0; i < 4; i++) {
                Method m = class_getInstanceMethod(tm, sels[i]);
                if (m && method_getImplementation(m) == reps[i]) n++;
            }
        }
        WARGDiagLog(@"自检 Turing 观测钩子=%d/4（期望 4）", n);
    } @catch (NSException *e) {
        WARGDiagLog(@"自检 Turing 探针异常: %@", e.reason);
    }
}

// ============================================================================
// 入口
// ============================================================================

__attribute__((constructor)) static void WARGEntry(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // 先在未伪装前记录原始宿主信息，便于确认分身包的真实 bundleId 与注入路径
        NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
        NSString *hostVer = info[@"CFBundleShortVersionString"] ?: @"?";
        NSString *hostBuild = info[@"CFBundleVersion"] ?: @"?";
        NSString *rawBundleId = info[@"CFBundleIdentifier"] ?: @"?";
        NSString *rawDisplay = info[@"CFBundleDisplayName"] ?: @"?";
        WARGDiagLog(@"启动 WARiskGuard v%s（宿主微信 %@ build %@）", WARGVersionString, hostVer, hostBuild);
        WARGDiagLog(@"宿主原始身份: bundleId=%@ displayName=%@", rawBundleId, rawDisplay);
        WARGDiagLog(@"宿主包路径: %@", [[NSBundle mainBundle] bundlePath]);
        WARGDiagLog(@"本插件镜像路径: %@", WARGSelfImagePath());
        WARG_LOG(@"启动，注入微信进程");

        WARGLoadConfig();
        WARGInstallCrashLogger();

        WARGInstallJailHooks();
        WARGInstallSecInfoHooks();
        WARGInstallSecReportHooks();
        WARGInstallClientCheckHooks();
        WARGInstallDeviceHooks();
        WARGInstallAppUtilHooks();
        WARGInstallBundleHooks();
        WARGInstallPayHooks();
        WARGInstallGogwcsHooks();
        WARGInstallTuringHooks();

        WARGDiagLog(@"钩子安装完成: 成功 %d / 尝试 %d", gHookInstalled, gHookAttempted);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            WARGCheckHooks("4s");
            WARGRunSelfTest();
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15.0 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            WARGCheckHooks("15s");
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45.0 * NSEC_PER_SEC)),
                       dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
            WARGCheckHooks("45s");
        });
    });
}
