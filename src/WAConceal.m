// 密友隐藏态引擎：锁定/临时解锁、摇一摇隐藏、离开前台隐藏、搜索框密码解锁、
// Face ID 校验、通知拦截/伪装（UNUserNotificationCenter addNotificationRequest）。
// 设计：只做通用运行时 hook（UIWindow motionEnded / UITextField 文本变化通知 /
// UNNotificationCenter addNotificationRequest），不依赖 8.0.75 宿主私有类名。
#import "WAConceal.h"
#import "WAConfig.h"
#import "WAFriendVault.h"
#include <dlfcn.h>

static BOOL gWAUnlocked = NO;
static CFAbsoluteTime gWALastResignTime = 0;
static IMP gWAGestureOrigMotion = NULL;
static IMP gWANotifOrigAddRequest = NULL;
static BOOL gWAConcealInstalled = NO;

static void WAWindowMotionEndedIMP(id self, SEL _cmd, UIEvent *event);
static void WAAddNotificationRequestIMP(id self, SEL _cmd, id request, id completion);

@interface WAConceal (Private)
+ (void)checkSearchUnlockText:(NSString *)text;
+ (void)collectStrings:(id)obj into:(NSMutableString *)out depth:(NSInteger)depth;
+ (NSInteger)notifyModeForCurrentState;
@end

@implementation WAConceal

+ (void)install {
    if (gWAConcealInstalled) return;
    gWAConcealInstalled = YES;

    // 1) 摇一摇：hook UIWindow 的 motionEnded:withEvent:
    SEL motionSel = @selector(motionEnded:withEvent:);
    Method motionM = class_getInstanceMethod([UIWindow class], motionSel);
    if (motionM) {
        gWAGestureOrigMotion = method_getImplementation(motionM);
        const char *enc = method_getTypeEncoding(motionM);
        if (class_addMethod([UIWindow class], motionSel, (IMP)WAWindowMotionEndedIMP, enc)) {
            WADiagLog(@"密友·已 hook 摇一摇(UIWindow motionEnded)");
        } else {
            method_setImplementation(motionM, (IMP)WAWindowMotionEndedIMP);
            WADiagLog(@"密友·已替换 UIWindow motionEnded");
        }
    } else {
        WADiagLog(@"密友·未找到 motionEnded:withEvent:，摇一摇隐藏不可用");
    }

    // 2) 通知拦截/伪装：hook -[UNUserNotificationCenter addNotificationRequest:withCompletionHandler:]
    SEL addReqSel = NSSelectorFromString(@"addNotificationRequest:withCompletionHandler:");
    Class uncCls = NSClassFromString(@"UNUserNotificationCenter");
    if (uncCls) {
        Method m = class_getInstanceMethod(uncCls, addReqSel);
        if (m && method_getImplementation(m) != (IMP)WAAddNotificationRequestIMP) {
            gWANotifOrigAddRequest = method_getImplementation(m);
            method_setImplementation(m, (IMP)WAAddNotificationRequestIMP);
            WADiagLog(@"密友·已 hook 通知调度 addNotificationRequest");
        } else {
            WADiagLog(@"密友·未找到通知调度方法，通知拦截不可用");
        }
    }

    // 3) 前后台通知
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        gWALastResignTime = CFAbsoluteTimeGetCurrent();
        if (WAConfig.shared.vaultEnabled && WAConfig.shared.vaultHideOnResign) {
            [WAConceal lockNow:@"微信离开前台"];
        }
    }];
    // 4) 搜索框输入解锁密码：监听全局文本输入变化
    [nc addObserverForName:UITextFieldTextDidChangeNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        id obj = note.object;
        if (![obj isKindOfClass:[UITextField class]]) return;
        [WAConceal checkSearchUnlockText:((UITextField *)obj).text];
    }];
    WADiagLog(@"密友·隐藏态引擎已安装(摇一摇=%@ 离开前台=%@ 通知=%d)",
              WAConfig.shared.vaultShakeHide ? @"开" : @"关",
              WAConfig.shared.vaultHideOnResign ? @"开" : @"关",
              uncCls != nil);
}

#pragma mark - 状态

+ (BOOL)isUnlockedTemporarily { return gWAUnlocked; }

+ (BOOL)isConcealed {
    WAConfig *cfg = WAConfig.shared;
    return cfg.vaultEnabled && !gWAUnlocked;
}

+ (void)lockNow:(NSString *)reason {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultEnabled) { gWAUnlocked = NO; return; }
    BOOL wasUnlocked = gWAUnlocked;
    gWAUnlocked = NO;
    [WAFriendVault invalidateHiddenCache];
    if (wasUnlocked) {
        [WAFriendVault refreshMainSessionList];
    }
    WADiagLog(@"密友·已重新隐藏(%@)", reason ?: @"");
}

+ (void)unlockTemporarily:(NSString *)reason {
    if (gWAUnlocked) return;
    gWAUnlocked = YES;
    [WAFriendVault invalidateHiddenCache];
    [WAFriendVault refreshMainSessionList];
    WADiagLog(@"密友·临时解锁(%@)", reason ?: @"");
}

#pragma mark - 搜索框输入密码解锁

+ (void)checkSearchUnlockText:(NSString *)text {
    @try {
        WAConfig *cfg = WAConfig.shared;
        if (!cfg.vaultEnabled || gWAUnlocked) return;
        NSString *pw = cfg.vaultPassword;
        if (!pw.length || !text.length) return;
        if (![text isEqualToString:pw]) return;
        WADiagLog(@"密友·搜索框输入解锁密码，尝试显示密友列表");
        // 开启 Face ID 时需要先通过身份校验
        [self authenticateWithCompletion:^(BOOL ok) {
            if (ok) {
                [WAConceal unlockTemporarily:@"搜索框输入密码"];
            } else {
                WADiagLog(@"密友·Face ID 校验未通过，保持隐藏");
            }
        }];
    } @catch (NSException *e) {}
}

#pragma mark - Face ID

+ (void)authenticateWithCompletion:(void (^)(BOOL ok))completion {
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultFaceID) { if (completion) completion(YES); return; }
    // 宿主微信未声明 NSFaceIDUsageDescription 时不能调用 Face ID（会被系统终止进程）
    id usage = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSFaceIDUsageDescription"];
    if (![usage isKindOfClass:[NSString class]] || ![(NSString *)usage length]) {
        WADiagLog(@"密友·宿主未声明 Face ID 用途，跳过当面校验");
        if (completion) completion(YES);
        return;
    }
    void *handle = dlopen("/System/Library/Frameworks/LocalAuthentication.framework/LocalAuthentication", RTLD_LAZY);
    Class ctxCls = NSClassFromString(@"LAContext");
    if (!ctxCls || !handle) {
        if (completion) completion(YES);
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            id ctx = ((id (*)(id, SEL))objc_msgSend)((id)ctxCls, sel_registerName("alloc"));
            ctx = ((id (*)(id, SEL))objc_msgSend)(ctx, sel_registerName("init"));
            SEL evalSel = NSSelectorFromString(@"evaluatePolicy:localizedReason:reply:");
            uintptr_t policy = 1; // LAPolicyDeviceOwnerAuthenticationWithBiometrics
            void (^reply)(BOOL, NSError *) = ^(BOOL success, NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    WADiagLog(@"密友·Face ID 校验结果: %@", success ? @"通过" : @"未通过");
                    if (completion) completion(success);
                });
            };
            ((void (*)(id, SEL, uintptr_t, id, id))objc_msgSend)(ctx, evalSel, policy, @"验证身份以显示密友列表", reply);
        } @catch (NSException *e) {
            if (completion) completion(YES);
        }
    });
}

#pragma mark - 通知拦截 / 伪装

+ (void)collectStrings:(id)obj into:(NSMutableString *)out depth:(NSInteger)depth {
    if (!obj || depth > 5) return;
    if ([obj isKindOfClass:[NSString class]]) { [out appendFormat:@"%@\n", obj]; return; }
    if ([obj isKindOfClass:[NSNumber class]]) { [out appendFormat:@"%@\n", obj]; return; }
    if ([obj isKindOfClass:[NSArray class]]) {
        for (id x in (NSArray *)obj) [self collectStrings:x into:out depth:depth + 1];
        return;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSDictionary *d = (NSDictionary *)obj;
        for (id k in d) {
            [self collectStrings:k into:out depth:depth + 1];
            [self collectStrings:d[k] into:out depth:depth + 1];
        }
        return;
    }
    if ([obj isKindOfClass:[NSData class]] && ((NSData *)obj).length < 8192) {
        NSString *s = [[NSString alloc] initWithData:(NSData *)obj encoding:NSUTF8StringEncoding];
        if (s.length) [out appendFormat:@"%@\n", s];
    }
}

+ (NSInteger)notifyModeForCurrentState {
    WAConfig *cfg = WAConfig.shared;
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive) {
        return cfg.vaultNotifyForeground;
    }
    if (gWALastResignTime > 0 && (CFAbsoluteTimeGetCurrent() - gWALastResignTime) <= 10.0) {
        return cfg.vaultNotifyFakeBackground;
    }
    return cfg.vaultNotifyBackground;
}

+ (id)processNotificationRequest:(id)request drop:(BOOL *)outDrop {
    if (outDrop) *outDrop = NO;
    if (!request) return request;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.vaultEnabled) return request;
    if (gWAUnlocked) return request; // 临时解锁期间正常显示通知
    NSSet<NSString *> *hidden = [WAFriendVault effectiveHiddenSessions];
    if (!hidden.count) return request;

    id content = [(id)request valueForKey:@"content"];
    if (!content) return request;
    NSString *ident = [(id)request valueForKey:@"identifier"];
    NSMutableString *blob = [NSMutableString string];
    if ([ident isKindOfClass:[NSString class]]) [blob appendFormat:@"%@\n", ident];
    [self collectStrings:[content valueForKey:@"userInfo"] into:blob depth:0];
    NSString *title = [content valueForKey:@"title"];
    NSString *subtitle = [content valueForKey:@"subtitle"];
    NSString *body = [content valueForKey:@"body"];
    [self collectStrings:title into:blob depth:0];
    [self collectStrings:subtitle into:blob depth:0];
    [self collectStrings:body into:blob depth:0];

    BOOL matched = NO;
    for (NSString *sid in hidden) {
        if (sid.length && [blob rangeOfString:sid].location != NSNotFound) { matched = YES; break; }
    }
    if (!matched) {
        // 标题/正文出现密友显示名（如消息预览只带昵称）
        NSString *text = [NSString stringWithFormat:@"%@ %@ %@", title ?: @"", subtitle ?: @"", body ?: @""];
        for (NSString *sid in hidden) {
            NSString *name = [WAFriendVault displayNameForSession:sid];
            if (name.length >= 2 && ![name isEqualToString:sid] && [text rangeOfString:name].location != NSNotFound) {
                matched = YES; break;
            }
        }
    }
    if (!matched) return request;

    NSInteger mode = [self notifyModeForCurrentState];
    if (mode == WAVaultNotifyNative) return request;
    if (mode == WAVaultNotifyDrop) {
        if (outDrop) *outDrop = YES;
        WADiagLog(@"密友·密友消息通知已拦截");
        return request;
    }
    // 伪装：替换标题/正文为伪装样式内容
    @try {
        id mutable = nil;
        if ([content respondsToSelector:@selector(mutableCopy)]) mutable = [content mutableCopy];
        if (!mutable) return request;
        NSString *ft = cfg.vaultFakeTitle.length ? cfg.vaultFakeTitle : @"微信团队";
        NSString *fb = cfg.vaultFakeBody.length ? cfg.vaultFakeBody : @"你有一条新消息";
        @try { [mutable setValue:ft forKey:@"title"]; } @catch (NSException *e) {}
        @try { [mutable setValue:@"" forKey:@"subtitle"]; } @catch (NSException *e) {}
        @try { [mutable setValue:fb forKey:@"body"]; } @catch (NSException *e) {}
        Class reqCls = NSClassFromString(@"UNNotificationRequest");
        SEL reqSel = NSSelectorFromString(@"requestWithIdentifier:content:trigger:");
        if (!reqCls || ![reqCls respondsToSelector:reqSel]) return request;
        id trigger = [(id)request valueForKey:@"trigger"];
        id newReq = ((id (*)(id, SEL, id, id, id))objc_msgSend)((id)reqCls, reqSel, ident ?: @"", mutable, trigger);
        if (newReq) {
            WADiagLog(@"密友·密友消息通知已伪装为: %@ / %@", ft, fb);
            return newReq;
        }
    } @catch (NSException *e) {
        WADiagLog(@"密友·通知伪装异常: %@", e.reason);
    }
    return request;
}

@end

#pragma mark - C hooks

static void WAWindowMotionEndedIMP(id self, SEL _cmd, UIEvent *event) {
    @try {
        if (event && event.type == UIEventTypeMotion && event.subtype == UIEventSubtypeMotionShake) {
            WAConfig *cfg = WAConfig.shared;
            if (cfg.vaultEnabled && cfg.vaultShakeHide) {
                WADiagLog(@"密友·检测到摇一摇");
                [WAConceal lockNow:@"摇一摇"];
            }
        }
    } @catch (NSException *e) {}
    if (gWAGestureOrigMotion) {
        ((void (*)(id, SEL, UIEvent *))gWAGestureOrigMotion)(self, _cmd, event);
    }
}

static void WAAddNotificationRequestIMP(id self, SEL _cmd, id request, id completion) {
    id toAdd = request;
    BOOL drop = NO;
    @try {
        toAdd = [WAConceal processNotificationRequest:request drop:&drop];
    } @catch (NSException *e) {
        toAdd = request;
        drop = NO;
    }
    if (drop) {
        if (completion) {
            void (^cb)(NSError *) = completion;
            cb(nil);
        }
        return;
    }
    if (gWANotifOrigAddRequest) {
        ((void (*)(id, SEL, id, id))gWANotifOrigAddRequest)(self, _cmd, toAdd ?: request, completion);
    }
}
