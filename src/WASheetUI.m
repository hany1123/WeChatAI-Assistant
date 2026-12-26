#import "WASheetUI.h"

// Apple WWDC 流体交互参数：底部 sheet 阻尼比 0.8、响应时间 0.3s
static const double kWASheetDamping = 0.8;
static const double kWASheetResponse = 0.3;

static UIFont *WAOpticFont(UIFont *base) {
    return [[UIFontMetrics defaultMetrics] scaledFontForFont:base];
}

static BOOL WAReduceMotion(void) {
    return UIAccessibilityIsReduceMotionEnabled();
}

static BOOL WAReduceTransparency(void) {
    return UIAccessibilityIsReduceTransparencyEnabled();
}

static void WASpringScale(UIView *view, CGFloat scale) {
    if (WAReduceMotion()) {
        view.transform = CGAffineTransformMakeScale(1, 1);
        return;
    }
    UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:kWASheetResponse
                                                                       dampingRatio:kWASheetDamping
                                                                         animations:^{
        view.transform = CGAffineTransformMakeScale(scale, scale);
    }];
    [anim startAnimation];
}

@implementation WASheetAction
- (instancetype)initWithTitle:(NSString *)title primary:(BOOL)primary handler:(void (^)(NSString *))handler {
    if (self = [super init]) {
        _title = [title copy] ?: @"";
        _primary = primary;
        _handler = [handler copy];
    }
    return self;
}
@end

@interface WAFluidSheetViewController () <UITextFieldDelegate>
@property (nonatomic, strong) UIVisualEffectView *glassView;
@property (nonatomic, strong) UITextField *inputField;
@property (nonatomic, strong, readwrite) UILabel *messageLabel;
@property (nonatomic, strong) UIStackView *buttonStack;
@property (nonatomic, copy) NSArray<WASheetAction *> *sheetActions;
@property (nonatomic, strong) WASheetAction *submittedAction;
@end

@implementation WAFluidSheetViewController

- (instancetype)initWithTitle:(NSString *)title
                      message:(NSString *)message
                    textValue:(NSString *)textValue
                       secure:(BOOL)secure
                 placeholder:(NSString *)placeholder
                      actions:(NSArray<WASheetAction *> *)actions {
    if (self = [super init]) {
        _sheetActions = actions ?: @[];
        self.title = title;
        [self buildUIWithTitle:title message:message textValue:textValue secure:secure placeholder:placeholder];
    }
    return self;
}

- (void)buildUIWithTitle:(NSString *)title
                 message:(NSString *)message
               textValue:(NSString *)textValue
                  secure:(BOOL)secure
             placeholder:(NSString *)placeholder {
    self.view.backgroundColor = [UIColor clearColor];

    UIBlurEffect *blur = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial];
    self.glassView = [[UIVisualEffectView alloc] initWithEffect:blur];
    self.glassView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.glassView];
    [NSLayoutConstraint activateConstraints:@[
        [self.glassView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.glassView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.glassView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [self.glassView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.glassView.contentView addSubview:scroll];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.glassView.contentView.leadingAnchor constant:24],
        [scroll.trailingAnchor constraintEqualToAnchor:self.glassView.contentView.trailingAnchor constant:-24],
        [scroll.topAnchor constraintEqualToAnchor:self.glassView.contentView.safeAreaLayoutGuide.topAnchor constant:20],
        [scroll.bottomAnchor constraintEqualToAnchor:self.glassView.contentView.safeAreaLayoutGuide.bottomAnchor constant:-20]
    ]];

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:scroll.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
        [stack.widthAnchor constraintEqualToAnchor:scroll.widthAnchor]
    ]];

    // 抓取指示条：提示可拖拽、可中断
    UIView *grabber = [[UIView alloc] init];
    grabber.backgroundColor = [[UIColor tertiaryLabelColor] colorWithAlphaComponent:0.5];
    grabber.layer.cornerRadius = 2.5;
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    [self.glassView.contentView addSubview:grabber];
    [NSLayoutConstraint activateConstraints:@[
        [grabber.widthAnchor constraintEqualToConstant:36],
        [grabber.heightAnchor constraintEqualToConstant:5],
        [grabber.topAnchor constraintEqualToAnchor:self.glassView.contentView.topAnchor constant:8],
        [grabber.centerXAnchor constraintEqualToAnchor:self.glassView.contentView.centerXAnchor]
    ]];

    UILabel *titleLabel = [[UILabel alloc] init];
    titleLabel.text = title;
    titleLabel.font = WAOpticFont([UIFont systemFontOfSize:24 weight:UIFontWeightBold]);
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.numberOfLines = 0;
    titleLabel.textColor = [UIColor labelColor];
    [stack addArrangedSubview:titleLabel];

    if (message.length) {
        UILabel *msgLabel = [[UILabel alloc] init];
        msgLabel.text = message;
        msgLabel.font = WAOpticFont([UIFont systemFontOfSize:15 weight:UIFontWeightRegular]);
        msgLabel.adjustsFontForContentSizeCategory = YES;
        msgLabel.numberOfLines = 0;
        msgLabel.textColor = WAReduceTransparency() ? [UIColor labelColor] : [UIColor secondaryLabelColor];
        self.messageLabel = msgLabel;
        [stack addArrangedSubview:msgLabel];
    }

    if (textValue != nil) {
        UITextField *tf = [[UITextField alloc] init];
        tf.text = textValue;
        tf.placeholder = placeholder;
        tf.secureTextEntry = secure;
        tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
        tf.autocorrectionType = UITextAutocorrectionTypeNo;
        tf.font = WAOpticFont([UIFont systemFontOfSize:16 weight:UIFontWeightRegular]);
        tf.adjustsFontForContentSizeCategory = YES;
        tf.textColor = [UIColor labelColor];
        tf.backgroundColor = [UIColor tertiarySystemGroupedBackgroundColor];
        tf.layer.cornerRadius = 12;
        tf.clipsToBounds = YES;
        tf.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 14, 1)];
        tf.leftViewMode = UITextFieldViewModeAlways;
        tf.translatesAutoresizingMaskIntoConstraints = NO;
        [tf.heightAnchor constraintEqualToConstant:48].active = YES;
        tf.delegate = self;
        self.inputField = tf;
        [stack addArrangedSubview:tf];
    }

    self.buttonStack = [[UIStackView alloc] init];
    self.buttonStack.axis = UILayoutConstraintAxisVertical;
    self.buttonStack.spacing = 10;
    [stack addArrangedSubview:self.buttonStack];

    for (WASheetAction *action in self.sheetActions) {
        UIButton *btn = [UIButton buttonWithType:UIButtonTypeCustom];
        btn.tag = [self.sheetActions indexOfObject:action];
        btn.titleLabel.font = WAOpticFont([UIFont systemFontOfSize:16 weight:action.primary ? UIFontWeightSemibold : UIFontWeightMedium]);
        btn.titleLabel.adjustsFontForContentSizeCategory = YES;
        btn.layer.cornerRadius = 12;
        btn.clipsToBounds = YES;
        btn.translatesAutoresizingMaskIntoConstraints = NO;
        [btn.heightAnchor constraintEqualToConstant:52].active = YES;
        UIColor *normal = action.primary ? [UIColor systemBlueColor] : [UIColor tertiarySystemGroupedBackgroundColor];
        UIColor *highlight = action.primary ? [[UIColor systemBlueColor] colorWithAlphaComponent:0.82]
                                            : [[UIColor secondarySystemGroupedBackgroundColor] colorWithAlphaComponent:0.95];
        [btn setBackgroundImage:[self solidImage:normal] forState:UIControlStateNormal];
        [btn setBackgroundImage:[self solidImage:highlight] forState:UIControlStateHighlighted];
        [btn setTitle:action.title forState:UIControlStateNormal];
        [btn setTitleColor:action.primary ? [UIColor whiteColor] : [UIColor labelColor] forState:UIControlStateNormal];
        // 按下即反馈：弹簧缩放 0.97，抬起弹回，动画可随时打断
        [btn addTarget:self action:@selector(buttonDown:) forControlEvents:UIControlEventTouchDown];
        [btn addTarget:self action:@selector(buttonUp:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
        [btn addTarget:self action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self.buttonStack addArrangedSubview:btn];
    }

    if (WAReduceTransparency()) {
        self.glassView.effect = nil;
        self.glassView.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    }
}

- (UIImage *)solidImage:(UIColor *)color {
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(1, 1)];
    return [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [color setFill];
        CGContextFillRect(ctx.CGContext, CGRectMake(0, 0, 1, 1));
    }];
}

- (void)buttonDown:(UIButton *)btn { WASpringScale(btn, 0.97); }
- (void)buttonUp:(UIButton *)btn { WASpringScale(btn, 1.0); }

- (void)buttonTapped:(UIButton *)btn {
    if (btn.tag < self.sheetActions.count) {
        WASheetAction *action = self.sheetActions[btn.tag];
        self.submittedAction = action;
        NSString *text = self.inputField.text ?: @"";
        [self dismissViewControllerAnimated:YES completion:^{
            if (action.handler) action.handler(text);
        }];
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.inputField && !WAReduceMotion()) {
        UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:kWASheetResponse
                                                                           dampingRatio:kWASheetDamping
                                                                             animations:^{
            self.inputField.alpha = 1.0;
        }];
        [anim startAnimation];
    }
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = self.sheetPresentationController;
        if (sheet) {
            sheet.detents = @[[UISheetPresentationControllerDetent mediumDetent],
                              [UISheetPresentationControllerDetent largeDetent]];
            sheet.prefersGrabberVisible = YES;
            sheet.preferredCornerRadius = 22;
            sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
        }
    }
}

@end

@implementation WASheetUI

+ (void)presentFrom:(UIViewController *)vc
              title:(NSString *)title
            message:(NSString *)message
          textValue:(NSString *)textValue
             secure:(BOOL)secure
        placeholder:(NSString *)placeholder
            actions:(NSArray<WASheetAction *> *)actions {
    UIViewController *presenting = vc ?: UIApplication.sharedApplication.keyWindow.rootViewController;
    if (!presenting) return;
    UIViewController *top = presenting.presentedViewController ?: presenting;
    WAFluidSheetViewController *sheet = [[WAFluidSheetViewController alloc] initWithTitle:title
                                                                                   message:message
                                                                                 textValue:textValue
                                                                                    secure:secure
                                                                               placeholder:placeholder
                                                                                    actions:actions];
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    [top presentViewController:sheet animated:!WAReduceMotion() completion:nil];
}

@end
