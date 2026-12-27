// 密友隐藏态引擎：锁定/临时解锁、摇一摇隐藏、离开前台隐藏、搜索框密码解锁、
// Face ID 校验、通知拦截/伪装（UNUserNotificationCenter addNotificationRequest）。
// 设计：只做通用运行时 hook（UIWindow motionEnded / UITextField 文本变化通知 /
// UNNotificationCenter addNotificationRequest），不依赖 8.0.75 宿主私有类名。
#import "WAConceal.h"
#import "WAConfig.h"
#import "WAFriendVault.h"
#include <dlfcn.h>
#import <objc/runtime.h>

static BOOL gWAUnlocked = NO;
static CFAbsoluteTime gWALastResignTime = 0;
static IMP gWAGestureOrigMotion = NULL;
static IMP gWANotifOrigAddRequest = NULL;
static IMP gWAOrigWindowLayout = NULL;
static BOOL gWAConcealInstalled = NO;

static void WAWindowMotionEndedIMP(id self, SEL _cmd, UIEvent *event);
static void WAWindowLayoutSubviewsIMP(id self, SEL _cmd);
static void WAAddNotificationRequestIMP(id self, SEL _cmd, id request, id completion);
static void WAOnTextFieldChangedIMP(id self, SEL _cmd, id sender);

typedef struct {
    const char *cls;
    const char *sel;
    IMP orig;
} WATextHookRec;
static WATextHookRec gWATextHooks[8];
static int gWATextHookCount = 0;

@interface WAConceal (Private)
+ (void)checkSearchUnlockText:(NSString *)text;
+ (void)checkSearchUnlockText:(NSString *)text fromSearch:(BOOL)fromSearch;
+ (void)collectStrings:(id)obj into:(NSMutableString *)out depth:(NSInteger)depth;
+ (NSInteger)notifyModeForCurrentState;
+ (void)jumpToHomeChatList;
@end

static UITabBarController *WAFindTabBarController(UIViewController *vc, NSInteger depth) {
    if (!vc || depth < 0) return nil;
    if ([vc isKindOfClass:[UITabBarController class]]) return (UITabBarController *)vc;
    UITabBarController *t = WAFindTabBarController(vc.presentedViewController, depth - 1);
    if (t) return t;
    for (UIViewController *c in vc.childViewControllers) {
        t = WAFindTabBarController(c, depth - 1);
        if (t) return t;
    }
    return nil;
}

static void WAInstallSearchTextHook(const char *clsName, const char *selName) {
    Class cls = objc_getClass(clsName);
    if (!cls) {
        WADiagLog(@"密友·未找到搜索类 %s，文本捕获跳过", clsName);
        return;
    }
    SEL sel = NSSelectorFromString([NSString stringWithUTF8String:selName]);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        WADiagLog(@"密友·%s 无 %s，文本捕获跳过", clsName, selName);
        return;
    }
    IMP orig = method_getImplementation(m);
    if (orig == (IMP)WAOnTextFieldChangedIMP) return;
    if (gWATextHookCount >= 8) return;
    gWATextHooks[gWATextHookCount].cls = clsName;
    gWATextHooks[gWATextHookCount].sel = selName;
    gWATextHooks[gWATextHookCount].orig = orig;
    gWATextHookCount++;
    method_setImplementation(m, (IMP)WAOnTextFieldChangedIMP);
    WADiagLog(@"密友·已 hook 搜索文本回调 %s %s", clsName, selName);
}

// 主界面标题「微信」三击恢复显示（标题三击 → Face ID（如开启）→ 临时解锁）
static char kWATripleTapKey;
@interface WATripleTapHelper : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
+ (void)attachAll;
- (void)attachToWindow:(UIWindow *)window;
- (void)handleTripleTap:(UITapGestureRecognizer *)g;
@end
@implementation WATripleTapHelper
+ (instancetype)shared {
    static WATripleTapHelper *h = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ h = [[WATripleTapHelper alloc] init]; });
    return h;
}
+ (void)attachAll {
    NSMutableArray<UIWindow *> *wins = [NSMutableArray array];
    @try {
        for (UIScene *sc in UIApplication.sharedApplication.connectedScenes) {
            if ([sc isKindOfClass:[UIWindowScene class]]) {
                [wins addObjectsFromArray:((UIWindowScene *)sc).windows];
            }
        }
        [wins addObjectsFromArray:UIApplication.sharedApplication.windows];
    } @catch (NSException *e) {}
    for (UIWindow *w in wins) {
        [[self shared] attachToWindow:w];
    }
}
- (void)attachToWindow:(UIWindow *)window {
    if (!window) return;
    if (objc_getAssociatedObject(window, &kWATripleTapKey)) return;
    UITapGestureRecognizer *gr = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTripleTap:)];
    gr.numberOfTapsRequired = 3;
    gr.numberOfTouchesRequired = 1;
    gr.cancelsTouchesInView = NO;
    gr.delaysTouchesEnded = NO;
    gr.delegate = self;
    [window addGestureRecognizer:gr];
    objc_setAssociatedObject(window, &kWATripleTapKey, @[gr, self], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    WADiagLog(@"密友·已安装标题三击手势(%@)", NSStringFromClass([window class]));
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
+ (BOOL)point:(CGPoint)p hitsWeChatTitleInView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth < 0 || (!view.userInteractionEnabled && depth == 0)) return NO;
    if ([view isKindOfClass:[UITabBar class]]) return NO;
    CGPoint lp = [view convertPoint:p fromView:nil];
    if (!CGRectContainsPoint(view.bounds, lp)) return NO;
    if ([view isKindOfClass:[UILabel class]] && [((UILabel *)view).text isEqualToString:@"微信"]) return YES;
    if ([view isKindOfClass:[UIButton class]] &&
        [[((UIButton *)view) titleForState:UIControlStateNormal] isEqualToString:@"微信"]) return YES;
    for (UIView *sub in view.subviews) {
        if ([self point:p hitsWeChatTitleInView:sub depth:depth - 1]) return YES;
    }
    return NO;
}
- (void)handleTripleTap:(UITapGestureRecognizer *)g {
    @try {
        if (g.state != UIGestureRecognizerStateEnded) return;
        UIView *w = g.view;
        if (!w) return;
        CGPoint p = [g locationInView:w];
        if (p.y > 200) return; // 仅顶部导航标题区域
        WAConfig *cfg = WAConfig.shared;
        if (!cfg.vaultEnabled || ![WAConceal isConcealed]) return;
        if (![WATripleTapHelper point:p hitsWeChatTitleInView:w depth:6]) {
            WADiagLog(@"密友·三击未命中「微信」标题 (y=%.0f 窗口=%@)", p.y, NSStringFromClass([w class]));
            return;
        }
        WADiagLog(@"密友·检测到标题三击，尝试恢复密友显示");
        [WAConceal authenticateWithCompletion:^(BOOL ok) {
            if (ok) {
                [WAConceal unlockTemporarily:@"标题三击"];
            } else {
                WADiagLog(@"密友·标题三击 Face ID 未通过，保持隐藏");
            }
        }];
    } @catch (NSException *e) {}
}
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
    // 5) 微信主搜索页的搜索框是宿主自定义输入控件（不是 UITextField，
    //    键盘输入不会发 UITextFieldTextDidChangeNotification），所以还要 hook
    //    搜索页的文本变化回调来读取搜索文本。
    WAInstallSearchTextHook("FTSHomeViewController", "onTextFieldChanged:");
    WAInstallSearchTextHook("FTSDetailResultViewController", "onTextFieldChanged:");
    WAInstallSearchTextHook("ContactsSearchController", "onTextFieldChanged:");
    WAInstallSearchTextHook("WCSearchBar", "onTextFieldChanged:");
    // 6) 兜底：UITextView / UISearchBar 文本变化通知
    [nc addObserverForName:UITextViewTextDidChangeNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        id obj = note.object;
        if ([obj isKindOfClass:[UITextView class]]) {
            [WAConceal checkSearchUnlockText:((UITextView *)obj).text];
        }
    }];
    [nc addObserverForName:@"UISearchBarTextDidChangeNotification" object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        id obj = note.object;
        if ([obj isKindOfClass:[UISearchBar class]]) {
            UITextField *tf = nil;
            @try { tf = [obj valueForKey:@"searchField"]; } @catch (NSException *e) {}
            if (![tf isKindOfClass:[UITextField class]]) {
                @try { tf = [obj valueForKey:@"textField"]; } @catch (NSException *e) {}
            }
            NSString *text = [tf isKindOfClass:[UITextField class]] ? tf.text : nil;
            if (!text.length) {
                @try { text = [obj valueForKey:@"text"]; } @catch (NSException *e) {}
            }
            [WAConceal checkSearchUnlockText:text fromSearch:YES];
        }
    }];
    // 7) 顶部标题「微信」三击恢复显示：给窗口挂三击手势。
    //    主窗口可能在插件加载前已创建、或不在 connectedScenes 枚举结果里，
    //    所以再 hook UIWindow -layoutSubviews，任何窗口一布局就补挂手势。
    [WATripleTapHelper attachAll];
    Class winCls = [UIWindow class];
    Method layoutM = class_getInstanceMethod(winCls, @selector(layoutSubviews));
    if (layoutM && method_getImplementation(layoutM) != (IMP)WAWindowLayoutSubviewsIMP) {
        const char *lenc = method_getTypeEncoding(layoutM);
        gWAOrigWindowLayout = method_getImplementation(layoutM);
        if (!class_addMethod(winCls, @selector(layoutSubviews), (IMP)WAWindowLayoutSubviewsIMP, lenc)) {
            method_setImplementation(layoutM, (IMP)WAWindowLayoutSubviewsIMP);
        }
        WADiagLog(@"密友·已 hook UIWindow layoutSubviews(补挂标题三击)");
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [WATripleTapHelper attachAll];
    });
    [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) { [WATripleTapHelper attachAll]; }];
    [nc addObserverForName:UIWindowDidBecomeKeyNotification object:nil queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        if ([note.object isKindOfClass:[UIWindow class]]) {
            [[WATripleTapHelper shared] attachToWindow:(UIWindow *)note.object];
        }
        [WATripleTapHelper attachAll];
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

// 搜索框匹配密码后：关闭搜索/弹层，切回微信 Tab 根聊天列表
+ (void)jumpToHomeChatList {
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            UIWindow *win = nil;
            for (UIWindow *w in UIApplication.sharedApplication.windows) {
                if (w.isKeyWindow) { win = w; break; }
            }
            if (!win) win = UIApplication.sharedApplication.windows.firstObject;
            UIViewController *root = win.rootViewController;
            if (!root) {
                WADiagLog(@"密友·跳转首页失败: 无根控制器");
                return;
            }
            if (root.presentedViewController) {
                [root dismissViewControllerAnimated:NO completion:nil];
            }
            if ([root isKindOfClass:[UINavigationController class]]) {
                [(UINavigationController *)root popToRootViewControllerAnimated:NO];
            }
            UITabBarController *tab = WAFindTabBarController(win.rootViewController, 4);
            if (tab) {
                if (tab.selectedIndex != 0) tab.selectedIndex = 0;
                UIViewController *sel = tab.selectedViewController;
                if ([sel isKindOfClass:[UINavigationController class]]) {
                    [(UINavigationController *)sel popToRootViewControllerAnimated:NO];
                }
                WADiagLog(@"密友·已跳转到微信首页聊天列表(tab=%lu)", (unsigned long)tab.selectedIndex);
            } else {
                WADiagLog(@"密友·未找到主 TabBar，已尝试返回根界面");
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [WAFriendVault refreshMainSessionList];
            });
        } @catch (NSException *e) {
            WADiagLog(@"密友·跳转首页异常: %@", e.reason);
        }
    });
}

#pragma mark - 搜索框输入密码解锁

+ (void)checkSearchUnlockText:(NSString *)text {
    [self checkSearchUnlockText:text fromSearch:NO];
}

+ (void)checkSearchUnlockText:(NSString *)text fromSearch:(BOOL)fromSearch {
    @try {
        WAConfig *cfg = WAConfig.shared;
        if (!cfg.vaultEnabled || gWAUnlocked) return;
        NSString *pw = cfg.vaultPassword;
        if (!pw.length || !text.length) return;
        if (![text isEqualToString:pw]) {
            if (text.length == pw.length) {
                WADiagLog(@"密友·搜索输入与密码长度一致但不匹配(len=%lu)", (unsigned long)text.length);
            }
            return;
        }
        WADiagLog(@"密友·搜索框输入解锁密码，尝试显示密友列表(fromSearch=%d)", fromSearch);
        // 密码校验已通过：不再要求 Face ID，直接恢复；来自搜索框时再跳回微信首页聊天列表
        [WAConceal unlockTemporarily:@"搜索框输入密码"];
        if (fromSearch) [WAConceal jumpToHomeChatList];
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

static void WAExtractAndCheckSearchText(id self, id sender, NSString *tag) {
    NSString *text = nil;
    @try {
        if (self && [self respondsToSelector:NSSelectorFromString(@"searchBarText")]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"searchBarText"));
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) text = (NSString *)v;
        }
    } @catch (NSException *e) {}
    if (!text.length && sender) {
        @try {
            if ([sender respondsToSelector:@selector(text)]) {
                id v = ((id (*)(id, SEL))objc_msgSend)(sender, @selector(text));
                if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) text = (NSString *)v;
            }
        } @catch (NSException *e) {}
    }
    if (!text.length && sender) {
        @try {
            id v = [sender valueForKey:@"text"];
            if ([v isKindOfClass:[NSString class]] && ((NSString *)v).length) text = (NSString *)v;
        } @catch (NSException *e) {}
    }
    if (!text.length) return;
    // 防止同一文本（如 markedText / 通知重复回调）反复触发
    static NSString *lastSeen = nil;
    static NSTimeInterval lastTime = 0;
    NSTimeInterval now = CFAbsoluteTimeGetCurrent();
    if (lastSeen && [lastSeen isEqualToString:text] && now - lastTime < 0.05) return;
    lastSeen = text;
    lastTime = now;
    [WAConceal checkSearchUnlockText:text fromSearch:YES];
    (void)tag;
}

static void WAOnTextFieldChangedIMP(id self, SEL _cmd, id sender) {
    for (int i = 0; i < gWATextHookCount; i++) {
        SEL hooked = NSSelectorFromString([NSString stringWithUTF8String:gWATextHooks[i].sel]);
        if (hooked && sel_isEqual(_cmd, hooked)) {
            Class c = objc_getClass(gWATextHooks[i].cls);
            if (c && [self isKindOfClass:c]) {
                IMP orig = gWATextHooks[i].orig;
                if (orig) ((void (*)(id, SEL, id))orig)(self, _cmd, sender);
                break;
            }
        }
    }
    @try { WAExtractAndCheckSearchText(self, sender, @"搜索页"); } @catch (NSException *e) {}
}

static void WAWindowMotionEndedIMP(id self, SEL _cmd, UIEvent *event) {
    @try {
        if (event && event.type == UIEventTypeMotion) {
            WAConfig *cfg = WAConfig.shared;
            if (cfg.vaultEnabled) {
                WADiagLog(@"密友·收到运动事件 subtype=%ld", (long)event.subtype);
            }
            if (event.subtype == UIEventSubtypeMotionShake && cfg.vaultEnabled && cfg.vaultShakeHide) {
                static CFAbsoluteTime lastShake = 0;
                CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
                if (now - lastShake > 1.0) {
                    lastShake = now;
                    WADiagLog(@"密友·检测到摇一摇");
                    // 不在运动事件回调里同步重建会话/刷新界面，避免重入宿主 UI 导致闪退
                    dispatch_async(dispatch_get_main_queue(), ^{
                        @try {
                            [WAConceal lockNow:@"摇一摇"];
                        } @catch (NSException *e) {
                            WADiagLog(@"密友·摇一摇隐藏异常: %@", e.reason);
                        }
                    });
                }
            }
        }
    } @catch (NSException *e) {}
    if (gWAGestureOrigMotion) {
        ((void (*)(id, SEL, UIEvent *))gWAGestureOrigMotion)(self, _cmd, event);
    }
}

static void WAWindowLayoutSubviewsIMP(id self, SEL _cmd) {
    if (gWAOrigWindowLayout) {
        ((void (*)(id, SEL))gWAOrigWindowLayout)(self, _cmd);
    }
    @try {
        if ([(id)self isKindOfClass:[UIWindow class]]) {
            [[WATripleTapHelper shared] attachToWindow:(UIWindow *)self];
        }
    } @catch (NSException *e) {}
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
