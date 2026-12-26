// 聊天页导航栏 AI 按钮（8.0.81 主二进制取证：聊天页控制器为 BaseMsgContentViewController）
//   - BaseMsgContentViewController -viewWillAppear: @ 0x365c38（挂载/刷新按钮状态）
//   - BaseMsgContentViewController -viewDidLayoutSubviews @ 0x34c494（保持按钮在最上层）
//   - -[BaseMsgContentViewController GetContact] @ 0x365820 返回当前会话 CContact（CBaseContact.m_nsUsrName 为会话 id）
// 交互：关闭=灰色胶囊，开启=绿色胶囊；点击切换当前会话自动回复开关并写配置。
#import "WAChatBarButton.h"
#import "WAConfig.h"
#import "WAChatSessionUI.h"
#import "WACore.h"
#import "WAPrefix.h"
#import "WASheetUI.h"
#import <UIKit/UIKit.h>

static const NSInteger kWAChatAIBtnTag = 0x57414901;
static IMP gOrigChatViewWillAppear = NULL;
static IMP gOrigChatViewDidLayout = NULL;

#pragma mark - 目标

@interface WAChatBarButton ()
+ (NSString *)sessionForController:(id)vc;
+ (void)applyStyle:(UIButton *)btn on:(BOOL)on;
+ (void)attachToController:(id)vc;
+ (void)toggleForController:(id)vc;
+ (void)presentPanelForController:(id)vc;
+ (void)refreshAppearanceForController:(id)vc;
@end


@interface WAChatBarTarget : NSObject
+ (instancetype)shared;
- (void)onTapAI:(UIButton *)btn;
@end

// 弱引用包装：避免 OBJC_ASSOCIATION_ASSIGN 在 VC 已释放后留下悬空指针（点击即闪退）
@interface WAWeakVCRef : NSObject
@property (nonatomic, weak) UIViewController *vc;
@end
@implementation WAWeakVCRef
@end

@implementation WAChatBarTarget
+ (instancetype)shared {
    static WAChatBarTarget *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[WAChatBarTarget alloc] init]; });
    return inst;
}
- (void)onTapAI:(UIButton *)btn {
    id ref = objc_getAssociatedObject(btn, @selector(onTapAI:));
    UIViewController *vc = [ref isKindOfClass:[WAWeakVCRef class]] ? ((WAWeakVCRef *)ref).vc : nil;
    if (!vc) return;
    @try { [WAChatBarButton presentPanelForController:vc]; }
    @catch (NSException *e) { WADiagLog(@"AI 按钮点击异常: %@", e.reason); }
}
@end

@implementation WAChatBarButton

+ (NSString *)sessionForController:(id)vc {
    if (!vc) return nil;
    @try {
        if ([vc respondsToSelector:@selector(GetContact)]) {
            id c = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(GetContact));
            if (c) {
                for (NSString *k in @[@"m_nsUsrName", @"m_nsUserName", @"m_nsChatName"]) {
                    id u = nil;
                    @try { u = [c valueForKey:k]; } @catch (NSException *e) {}
                    if ([u isKindOfClass:[NSString class]] && [(NSString *)u length]) return u;
                }
            }
        }
    } @catch (NSException *e) {}
    for (NSString *k in @[@"m_contact", @"m_chatContact", @"m_chatRoomContact", @"m_sessionId"]) {
        @try {
            id c = [vc valueForKey:k];
            if ([c isKindOfClass:[NSString class]] && [(NSString *)c length]) return c;
            if (c) {
                id u = [c valueForKey:@"m_nsUsrName"];
                if ([u isKindOfClass:[NSString class]] && [(NSString *)u length]) return u;
            }
        } @catch (NSException *e) {}
    }
    return nil;
}

+ (void)applyStyle:(UIButton *)btn on:(BOOL)on {
    if (on) {
        btn.backgroundColor = [UIColor systemGreenColor];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        btn.backgroundColor = [UIColor colorWithWhite:0.55 alpha:0.28];
        [btn setTitleColor:[UIColor secondaryLabelColor] forState:UIControlStateNormal];
    }
}

+ (void)attachToController:(id)vc {
    if (![vc isKindOfClass:[UIViewController class]]) return;
    // 视图层级操作必须在主线程（极端情况下 viewWillAppear 可能在非主线程被调起）
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self attachToController:vc]; });
        return;
    }
    UIViewController *c = (UIViewController *)vc;
    if (c.isBeingDismissed || c.isMovingFromParentViewController) return;
    UIView *view = c.view;
    if (!view) return;
    NSString *session = [self sessionForController:vc];
    if (session.length) WARecordChatSession(session);

    UIButton *btn = (UIButton *)[view viewWithTag:kWAChatAIBtnTag];
    if (!btn) {
        btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = kWAChatAIBtnTag;
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        btn.layer.cornerRadius = 15;
        btn.clipsToBounds = YES;
        btn.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
        [btn setTitle:@"AI" forState:UIControlStateNormal];
        btn.contentEdgeInsets = UIEdgeInsetsMake(0, 7, 0, 7);
        btn.accessibilityLabel = @"AI 助手开关";
        WAWeakVCRef *ref = [[WAWeakVCRef alloc] init];
        ref.vc = c;
        objc_setAssociatedObject(btn, @selector(onTapAI:), ref, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [btn addTarget:[WAChatBarTarget shared] action:@selector(onTapAI:) forControlEvents:UIControlEventTouchUpInside];
        [view addSubview:btn];
        // 贴在状态栏下方的导航栏标题行内（聊天页用自绘导航栏，VC 的 safeAreaLayoutGuide.top 已落到导航栏下方，不能用）
        CGFloat statusTop = 0;
        for (UIWindow *w in UIApplication.sharedApplication.windows) {
            if (w.isKeyWindow) { statusTop = w.safeAreaInsets.top; break; }
        }
        if (statusTop < 20) statusTop = 47;
        [NSLayoutConstraint activateConstraints:@[
            [btn.topAnchor constraintEqualToAnchor:view.topAnchor constant:statusTop + 6],
            [btn.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-54],
            [btn.heightAnchor constraintEqualToConstant:30],
            [btn.widthAnchor constraintGreaterThanOrEqualToConstant:38],
        ]];
    }
    // 总开关关闭时隐藏聊天页 AI 按钮，并禁止点击
    BOOL masterOn = WAConfig.shared.enabled;
    btn.hidden = (session.length == 0) || !masterOn;
    btn.userInteractionEnabled = masterOn;
    BOOL on = (session.length && masterOn) ? [[WAConfig shared] isSessionAllowed:session] : NO;
    [self applyStyle:btn on:on];
    if (btn.superview == view && view.subviews.lastObject != btn) {
        [view bringSubviewToFront:btn];
    }
}

+ (void)refreshAppearanceForController:(id)vc {
    if (![vc isKindOfClass:[UIViewController class]]) return;
    NSString *session = [self sessionForController:vc];
    UIButton *btn = (UIButton *)[[(UIViewController *)vc view] viewWithTag:kWAChatAIBtnTag];
    if (btn && session.length) [self applyStyle:btn on:[WAConfig.shared isSessionAllowed:session]];
}

+ (void)presentPanelForController:(id)vc {
    if (![vc isKindOfClass:[UIViewController class]]) return;
    UIViewController *c = (UIViewController *)vc;
    NSString *session = [self sessionForController:vc];
    if (!session.length) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.enabled) {
        dispatch_async(dispatch_get_main_queue(), ^{
            WASheetAction *ok = [[WASheetAction alloc] initWithTitle:@"好" primary:YES handler:nil];
            [WASheetUI presentFrom:c title:@"AI 助手已停用"
                           message:@"总开关当前是关闭状态。请先到设置页打开「启用 AI 助手」，再为某个会话开启自动回复。"
                         textValue:nil secure:NO placeholder:nil actions:@[ok]];
        });
        return;
    }
    WAChatSessionViewController *panel = [[WAChatSessionViewController alloc] initWithSession:session];
    panel.onChange = ^{
        @try { [WAChatBarButton refreshAppearanceForController:vc]; } @catch (NSException *e) {}
    };
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:panel];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = nav.sheetPresentationController;
        if (sheet) {
            sheet.detents = @[[UISheetPresentationControllerDetent largeDetent]];
            sheet.prefersGrabberVisible = YES;
            sheet.preferredCornerRadius = 20;
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [c presentViewController:nav animated:!UIAccessibilityIsReduceMotionEnabled() completion:nil];
    });
}

+ (void)toggleForController:(id)vc {
    NSString *session = [self sessionForController:vc];
    if (!session.length) return;
    WAConfig *cfg = WAConfig.shared;
    if (!cfg.enabled) {
        WADiagLog(@"聊天页 AI 按钮点击被拦截: 插件总开关已关闭 session=%@", session);
        if ([vc isKindOfClass:[UIViewController class]]) {
            UIViewController *c = (UIViewController *)vc;
            dispatch_async(dispatch_get_main_queue(), ^{
                WASheetAction *ok = [[WASheetAction alloc] initWithTitle:@"好" primary:YES handler:nil];
                [WASheetUI presentFrom:c title:@"AI 助手已停用"
                               message:@"总开关当前是关闭状态。请先到设置页打开「启用 AI 助手」，再开启某个会话的自动回复。"
                             textValue:nil secure:NO placeholder:nil actions:@[ok]];
            });
        }
        return;
    }
    BOOL now = ![cfg isSessionAllowed:session];
    [cfg setSessionEnabled:session enabled:now];
    UIButton *btn = nil;
    if ([vc isKindOfClass:[UIViewController class]]) {
        btn = (UIButton *)[[(UIViewController *)vc view] viewWithTag:kWAChatAIBtnTag];
    }
    if (btn) [self applyStyle:btn on:now];
    WADiagLog(@"聊天页 AI 按钮切换: session=%@ on=%d", session, now);
}

#pragma mark - Hook

static void WAChatWillAppearIMP(id self, SEL _cmd, BOOL animated) {
    if (gOrigChatViewWillAppear) {
        ((void (*)(id, SEL, BOOL))gOrigChatViewWillAppear)(self, _cmd, animated);
    }
    @try { [WAChatBarButton attachToController:self]; }
    @catch (NSException *e) { WADiagLog(@"AI 按钮挂载异常: %@", e.reason); }
}

static void WAChatDidLayoutIMP(id self, SEL _cmd) {
    if (gOrigChatViewDidLayout) {
        ((void (*)(id, SEL))gOrigChatViewDidLayout)(self, _cmd);
    }
    // 关键：绝不能在布局回调里再调用 bringSubviewToFront 触发新一轮布局（会造成 layout 重入死循环 → 闪退/卡死）
    // 只有按钮不在最上层且层级确实变化时才调整；且调整时不再触发对 VC 布局的反复调用。
    @try {
        if (![NSThread isMainThread]) return;
        UIView *v = [(UIViewController *)self view];
        if (!v || v.window == nil) return;
        UIButton *btn = (UIButton *)[v viewWithTag:kWAChatAIBtnTag];
        if (!btn || btn.hidden || btn.superview != v) return;
        NSArray *subs = v.subviews;
        if (subs.lastObject != btn && subs.count > 1) {
            [v exchangeSubviewAtIndex:[subs indexOfObject:btn] withSubviewAtIndex:subs.count - 1];
        }
    } @catch (NSException *e) {}
}

+ (void)install {
    Class cls = objc_getClass("BaseMsgContentViewController");
    if (!cls) {
        WADiagLog(@"AI 按钮: 未找到 BaseMsgContentViewController");
        return;
    }
    SEL appearSel = sel_registerName("viewWillAppear:");
    Method m1 = class_getInstanceMethod(cls, appearSel);
    const char *e1 = m1 ? method_getTypeEncoding(m1) : NULL;
    if (m1 && e1 && e1[0] == 'v') {
        gOrigChatViewWillAppear = method_getImplementation(m1);
        method_setImplementation(m1, (IMP)WAChatWillAppearIMP);
    }
    SEL layoutSel = sel_registerName("viewDidLayoutSubviews");
    Method m2 = class_getInstanceMethod(cls, layoutSel);
    const char *e2 = m2 ? method_getTypeEncoding(m2) : NULL;
    if (m2 && e2 && e2[0] == 'v') {
        gOrigChatViewDidLayout = method_getImplementation(m2);
        method_setImplementation(m2, (IMP)WAChatDidLayoutIMP);
    }
    WADiagLog(@"AI 按钮 hook: viewWillAppear=%d(%s) viewDidLayoutSubviews=%d(%s)",
              gOrigChatViewWillAppear != NULL, e1 ? e1 : "-",
              gOrigChatViewDidLayout != NULL, e2 ? e2 : "-");
}

@end
