// 聊天页导航栏 AI 按钮（8.0.81 主二进制取证：聊天页控制器为 BaseMsgContentViewController）
//   - BaseMsgContentViewController -viewWillAppear: @ 0x365c38（挂载/刷新按钮状态）
//   - BaseMsgContentViewController -viewDidLayoutSubviews @ 0x34c494（保持按钮在最上层）
//   - -[BaseMsgContentViewController GetContact] @ 0x365820 返回当前会话 CContact（CBaseContact.m_nsUsrName 为会话 id）
// 交互：关闭=灰色胶囊，开启=绿色胶囊；点击切换当前会话自动回复开关并写配置。
#import "WAChatBarButton.h"
#import "WAConfig.h"
#import "WAPrefix.h"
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
@end


@interface WAChatBarTarget : NSObject
+ (instancetype)shared;
- (void)onTapAI:(UIButton *)btn;
@end

@implementation WAChatBarTarget
+ (instancetype)shared {
    static WAChatBarTarget *inst = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[WAChatBarTarget alloc] init]; });
    return inst;
}
- (void)onTapAI:(UIButton *)btn {
    id vc = objc_getAssociatedObject(btn, @selector(onTapAI:));
    if (!vc) return;
    [WAChatBarButton toggleForController:vc];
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
    UIViewController *c = (UIViewController *)vc;
    UIView *view = c.view;
    if (!view) return;
    NSString *session = [self sessionForController:vc];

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
        objc_setAssociatedObject(btn, @selector(onTapAI:), vc, OBJC_ASSOCIATION_ASSIGN);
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
    btn.hidden = (session.length == 0);
    BOOL on = session.length ? [[WAConfig shared] isSessionAllowed:session] : NO;
    [self applyStyle:btn on:on];
    [view bringSubviewToFront:btn];
}

+ (void)toggleForController:(id)vc {
    NSString *session = [self sessionForController:vc];
    if (!session.length) return;
    WAConfig *cfg = WAConfig.shared;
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
    @try {
        UIButton *btn = (UIButton *)[[(UIViewController *)self view] viewWithTag:kWAChatAIBtnTag];
        if (btn) [[(UIViewController *)self view] bringSubviewToFront:btn];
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
