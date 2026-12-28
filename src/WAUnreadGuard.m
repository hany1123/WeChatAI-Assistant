// 密友/隐藏会话未读显示策略（v1.11.16 起）。
// 8.0.81 宿主链路：
//   MMNewSessionMgr -recountUnReadCount: 汇总总未读（隐藏会话通过 canShowInMainFrame 隐藏，
//   并未设置 isHidden 标记，因此会被计入总未读）；
//   NewMainFrameViewController -updateUnReadCount 用总未读拼出顶部标题「微信(N)」，
//   并调用 -setTabBarBadgeValue:forIndex:（index 0 = 微信 Tab）设置底部 Tab 角标；
//   NotificationActionsMgr +setApplicationIconBadgeNumber: 在 iOS 17+ 走
//   UNUserNotificationCenter -setBadgeCount:withCompletionHandler:，iOS 16 及以下走
//   UIApplication -setApplicationIconBadgeNumber:；resetBadge、本地推送设置角标同样走这两条路。
// 这里不改未读计数、不拦标题，只在「角标」出口处拦截为 0，
// 这样隐藏会话来消息时顶部仍显示「微信 (N)」，但 Tab/应用图标/通知中心都不显示角标。
#import "WAUnreadGuard.h"
#import "WAConfig.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <stdlib.h>

static BOOL gWAUnreadInstalled = NO;
static IMP gWAOrigSetIconBadge = NULL;   // -[UIApplication setApplicationIconBadgeNumber:]
static IMP gWAOrigSetBadgeCount = NULL;  // -[UNUserNotificationCenter setBadgeCount:withCompletionHandler:]

#define WA_MAX_TAB_CLASSES 8
static Class gWATabClasses[WA_MAX_TAB_CLASSES];
static IMP gWATabOrigs[WA_MAX_TAB_CLASSES];
static int gWATabCount = 0;

static IMP WAUnreadTabOrigForObject(id self) {
    Class c = object_getClass(self);
    while (c) {
        for (int i = 0; i < gWATabCount; i++) {
            if (gWATabClasses[i] == c) return gWATabOrigs[i];
        }
        c = class_getSuperclass(c);
    }
    return NULL;
}

// -setTabBarBadgeValue:forIndex: 两个参数都是 NSInteger（0 表示不显示角标）
static void WAUnreadTabBadgeIMP(id self, SEL _cmd, long value, long index) {
    if (index == 0 && value != 0 && WAConfig.shared.vaultEnabled) {
        WADiagLog(@"密友·已隐藏 Tab 角标(原=%ld -> 0)", value);
        value = 0;
    }
    IMP orig = WAUnreadTabOrigForObject(self);
    if (orig) ((void (*)(id, SEL, long, long))orig)(self, _cmd, value, index);
}

static void WAUnreadSetIconBadgeIMP(id self, SEL _cmd, long number) {
    if (number != 0 && WAConfig.shared.vaultEnabled) {
        WADiagLog(@"密友·已隐藏应用图标角标(原=%ld -> 0)", number);
        number = 0;
    }
    if (gWAOrigSetIconBadge) ((void (*)(id, SEL, long))gWAOrigSetIconBadge)(self, _cmd, number);
}

static void WAUnreadSetBadgeCountIMP(id self, SEL _cmd, long count, id handler) {
    if (count != 0 && WAConfig.shared.vaultEnabled) {
        WADiagLog(@"密友·已隐藏通知中心角标(原=%ld -> 0)", count);
        count = 0;
    }
    if (gWAOrigSetBadgeCount) ((void (*)(id, SEL, long, id))gWAOrigSetBadgeCount)(self, _cmd, count, handler);
}

// 只 hook 类自身实现的方法（class_copyMethodList），不同类各自保留自己的原始 IMP
static int WAUnreadHookTabClass(Class cls) {
    if (!cls || gWATabCount >= WA_MAX_TAB_CLASSES) return 0;
    SEL sel = sel_registerName("setTabBarBadgeValue:forIndex:");
    unsigned int n = 0;
    Method *list = class_copyMethodList(cls, &n);
    if (!list) return 0;
    Method found = NULL;
    for (unsigned int i = 0; i < n; i++) {
        if (method_getName(list[i]) == sel) {
            found = list[i];
            break;
        }
    }
    if (!found) {
        free(list);
        return 0;
    }
    IMP cur = method_getImplementation(found);
    if (cur == (IMP)WAUnreadTabBadgeIMP) {
        free(list);
        return 0;
    }
    gWATabClasses[gWATabCount] = cls;
    gWATabOrigs[gWATabCount] = cur;
    gWATabCount++;
    method_setImplementation(found, (IMP)WAUnreadTabBadgeIMP);
    WADiagLog(@"密友·已 hook Tab 角标: %@ setTabBarBadgeValue:forIndex:", NSStringFromClass(cls));
    free(list);
    return 1;
}

@implementation WAUnreadGuard

+ (void)install {
    if (gWAUnreadInstalled) return;
    gWAUnreadInstalled = YES;

    // 1) 底部 Tab 角标：先试 8.0.81 已知的两个 TabBar 类，找不到再全量扫描
    int hooked = 0;
    hooked += WAUnreadHookTabClass(objc_getClass("MMTabBarController"));
    hooked += WAUnreadHookTabClass(objc_getClass("NewMainTabBarViewController"));
    if (hooked == 0) {
        int total = objc_getClassList(NULL, 0);
        if (total > 0) {
            Class *classes = (Class *)malloc(sizeof(Class) * (size_t)total);
            if (classes) {
                int n = objc_getClassList(classes, total);
                for (int i = 0; i < n && hooked == 0; i++) {
                    hooked += WAUnreadHookTabClass(classes[i]);
                }
                free(classes);
            }
        }
    }
    if (hooked == 0) {
        WADiagLog(@"密友·未找到 setTabBarBadgeValue:forIndex:，Tab 角标可能无法隐藏");
    }

    // 2) 应用图标角标：UIApplication -setApplicationIconBadgeNumber:（iOS 16 及以下宿主路径）
    Class appCls = objc_getClass("UIApplication");
    if (appCls) {
        SEL sel = sel_registerName("setApplicationIconBadgeNumber:");
        Method m = class_getInstanceMethod(appCls, sel);
        if (m && method_getImplementation(m) != (IMP)WAUnreadSetIconBadgeIMP) {
            gWAOrigSetIconBadge = method_getImplementation(m);
            method_setImplementation(m, (IMP)WAUnreadSetIconBadgeIMP);
            WADiagLog(@"密友·已 hook 应用图标角标: UIApplication setApplicationIconBadgeNumber:");
        } else if (!m) {
            WADiagLog(@"密友·未找到 UIApplication setApplicationIconBadgeNumber:");
        }
    } else {
        WADiagLog(@"密友·未找到 UIApplication 类");
    }

    // 3) 通知中心角标：UNUserNotificationCenter -setBadgeCount:withCompletionHandler:（iOS 17+ 宿主路径）
    Class uncCls = objc_getClass("UNUserNotificationCenter");
    if (uncCls) {
        SEL sel = NSSelectorFromString(@"setBadgeCount:withCompletionHandler:");
        Method m = class_getInstanceMethod(uncCls, sel);
        if (m && method_getImplementation(m) != (IMP)WAUnreadSetBadgeCountIMP) {
            gWAOrigSetBadgeCount = method_getImplementation(m);
            method_setImplementation(m, (IMP)WAUnreadSetBadgeCountIMP);
            WADiagLog(@"密友·已 hook 通知中心角标: UNUserNotificationCenter setBadgeCount:withCompletionHandler:");
        } else if (!m) {
            WADiagLog(@"密友·未找到 UNUserNotificationCenter setBadgeCount:withCompletionHandler:");
        }
    } else {
        WADiagLog(@"密友·未找到 UNUserNotificationCenter 类");
    }
}

@end
