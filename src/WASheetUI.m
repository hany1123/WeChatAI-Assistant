#import "WASheetUI.h"

static UIFont *WAOpticFont(UIFont *base) {
    return [[UIFontMetrics defaultMetrics] scaledFontForFont:base];
}

static BOOL WAReduceMotion(void) {
    return UIAccessibilityIsReduceMotionEnabled();
}

@interface WASheetAction ()
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, assign, readwrite) BOOL primary;
@property (nonatomic, copy, readwrite) void (^handler)(NSString *inputText);
@end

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

@interface WAFluidSheetViewController () <UITextViewDelegate, UITextFieldDelegate>
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong, readwrite) UILabel *messageLabel;
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UITextField *secureField;
@property (nonatomic, strong) UILabel *placeholderLabel;
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIStackView *buttonStack;
@property (nonatomic, strong) NSLayoutConstraint *textHeightConstraint;
@property (nonatomic, strong) NSLayoutConstraint *buttonBottomConstraint;
@property (nonatomic, copy) NSArray<WASheetAction *> *sheetActions;
@property (nonatomic, strong) WASheetAction *submittedAction;
@property (nonatomic, assign) BOOL hasInput;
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
        _hasInput = (textValue != nil);
        self.title = title;
        [self buildUIWithMessage:message textValue:textValue secure:secure placeholder:placeholder];
    }
    return self;
}

- (void)setTitle:(NSString *)title {
    [super setTitle:title];
    if (self.titleLabel) self.titleLabel.text = title ?: @"";
}

- (void)buildUIWithMessage:(NSString *)message
                 textValue:(NSString *)textValue
                    secure:(BOOL)secure
               placeholder:(NSString *)placeholder {
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    UIScrollView *scroll = [[UIScrollView alloc] init];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [self.view addSubview:scroll];
    self.scrollView = scroll;

    UIStackView *stack = [[UIStackView alloc] init];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 14;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:stack];
    self.contentStack = stack;

    self.titleLabel = [[UILabel alloc] init];
    self.titleLabel.text = self.title ?: @"";
    self.titleLabel.font = WAOpticFont([UIFont systemFontOfSize:22 weight:UIFontWeightBold]);
    self.titleLabel.adjustsFontForContentSizeCategory = YES;
    self.titleLabel.numberOfLines = 0;
    self.titleLabel.textColor = [UIColor labelColor];
    [stack addArrangedSubview:self.titleLabel];

    if (message.length) {
        UILabel *msgLabel = [[UILabel alloc] init];
        msgLabel.text = message;
        msgLabel.font = WAOpticFont([UIFont systemFontOfSize:15 weight:UIFontWeightRegular]);
        msgLabel.adjustsFontForContentSizeCategory = YES;
        msgLabel.numberOfLines = 0;
        msgLabel.textColor = [UIColor secondaryLabelColor];
        self.messageLabel = msgLabel;
        [stack addArrangedSubview:msgLabel];
    }

    if (textValue != nil) {
        UIView *box = [[UIView alloc] init];
        box.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        box.layer.cornerRadius = 14;
        box.layer.cornerCurve = kCACornerCurveContinuous;
        box.translatesAutoresizingMaskIntoConstraints = NO;

        if (secure) {
            UITextField *tf = [[UITextField alloc] init];
            tf.text = textValue;
            tf.placeholder = placeholder;
            tf.secureTextEntry = YES;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
            tf.font = WAOpticFont([UIFont systemFontOfSize:16 weight:UIFontWeightRegular]);
            tf.adjustsFontForContentSizeCategory = YES;
            tf.textColor = [UIColor labelColor];
            tf.translatesAutoresizingMaskIntoConstraints = NO;
            tf.delegate = self;
            tf.returnKeyType = UIReturnKeyDone;
            [box addSubview:tf];
            [NSLayoutConstraint activateConstraints:@[
                [tf.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:14],
                [tf.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-14],
                [tf.topAnchor constraintEqualToAnchor:box.topAnchor constant:4],
                [tf.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-4],
                [tf.heightAnchor constraintEqualToConstant:46]
            ]];
            self.secureField = tf;
        } else {
            UITextView *tv = [[UITextView alloc] init];
            tv.text = textValue;
            tv.font = WAOpticFont([UIFont systemFontOfSize:16 weight:UIFontWeightRegular]);
            tv.adjustsFontForContentSizeCategory = YES;
            tv.textColor = [UIColor labelColor];
            tv.backgroundColor = [UIColor clearColor];
            tv.delegate = self;
            tv.scrollEnabled = NO;
            tv.textContainerInset = UIEdgeInsetsMake(10, 9, 10, 9);
            tv.textContainer.lineFragmentPadding = 6;
            tv.translatesAutoresizingMaskIntoConstraints = NO;
            [box addSubview:tv];

            UILabel *ph = [[UILabel alloc] init];
            ph.text = placeholder;
            ph.font = tv.font;
            ph.textColor = [UIColor tertiaryLabelColor];
            ph.numberOfLines = 1;
            ph.translatesAutoresizingMaskIntoConstraints = NO;
            ph.hidden = textValue.length > 0;
            [box addSubview:ph];
            self.placeholderLabel = ph;

            CGFloat minH = (textValue.length > 40) ? 150 : 62;
            self.textHeightConstraint = [tv.heightAnchor constraintEqualToConstant:minH];
            [NSLayoutConstraint activateConstraints:@[
                [tv.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:5],
                [tv.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-5],
                [tv.topAnchor constraintEqualToAnchor:box.topAnchor constant:2],
                [tv.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-2],
                self.textHeightConstraint,
                [ph.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:20],
                [ph.topAnchor constraintEqualToAnchor:box.topAnchor constant:12],
                [ph.trailingAnchor constraintLessThanOrEqualToAnchor:box.trailingAnchor constant:-16]
            ]];
            self.textView = tv;
        }
        [stack addArrangedSubview:box];
    }

    UIStackView *btnStack = [[UIStackView alloc] init];
    btnStack.axis = UILayoutConstraintAxisVertical;
    btnStack.spacing = 10;
    btnStack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:btnStack];
    self.buttonStack = btnStack;

    NSArray<WASheetAction *> *actions = self.sheetActions;
    if (actions.count == 2) {
        // 两个按钮横向排布：次要在左、主按钮在右（iOS 表单习惯）
        UIStackView *row = [[UIStackView alloc] init];
        row.axis = UILayoutConstraintAxisHorizontal;
        row.spacing = 10;
        row.distribution = UIStackViewDistributionFillEqually;
        row.translatesAutoresizingMaskIntoConstraints = NO;
        WASheetAction *a0 = actions[0], *a1 = actions[1];
        UIButton *b0 = [self makeButtonForAction:a0 index:0];
        UIButton *b1 = [self makeButtonForAction:a1 index:1];
        if (a0.primary && !a1.primary) { [row addArrangedSubview:b1]; [row addArrangedSubview:b0]; }
        else { [row addArrangedSubview:b0]; [row addArrangedSubview:b1]; }
        [btnStack addArrangedSubview:row];
    } else if (actions.count > 2) {
        for (NSUInteger i = 0; i < actions.count; i++) {
            [btnStack addArrangedSubview:[self makeButtonForAction:actions[i] index:i]];
        }
    } else if (actions.count == 1) {
        [btnStack addArrangedSubview:[self makeButtonForAction:actions[0] index:0]];
    }

    // 约束
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:btnStack.topAnchor constant:-12],

        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-8],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40],

        [btnStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
        [btnStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20]
    ]];

    if (@available(iOS 15.0, *)) {
        NSLayoutYAxisAnchor *kbTop = self.view.keyboardLayoutGuide.topAnchor;
        self.buttonBottomConstraint = [btnStack.bottomAnchor constraintEqualToAnchor:kbTop constant:-12];
        self.buttonBottomConstraint.priority = 750;
        self.buttonBottomConstraint.active = YES;
        // 键盘收起时贴安全区底部
        NSLayoutConstraint *safe = [btnStack.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12];
        safe.priority = 500;
        safe.active = YES;
    } else {
        self.buttonBottomConstraint = [btnStack.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-12];
        self.buttonBottomConstraint.active = YES;
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(waKeyboardChange:)
                                                     name:UIKeyboardWillChangeFrameNotification object:nil];
    }
}

- (UIButton *)makeButtonForAction:(WASheetAction *)action index:(NSUInteger)index {
    UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
    btn.tag = (NSInteger)index;
    btn.translatesAutoresizingMaskIntoConstraints = NO;
    btn.titleLabel.font = WAOpticFont([UIFont systemFontOfSize:17 weight:action.primary ? UIFontWeightSemibold : UIFontWeightMedium]);
    btn.titleLabel.adjustsFontForContentSizeCategory = YES;
    btn.layer.cornerRadius = 14;
    btn.layer.cornerCurve = kCACornerCurveContinuous;
    btn.clipsToBounds = YES;
    [btn.heightAnchor constraintEqualToConstant:50].active = YES;
    [btn setTitle:action.title forState:UIControlStateNormal];
    if (action.primary) {
        btn.backgroundColor = [UIColor systemBlueColor];
        [btn setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    } else {
        btn.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
        [btn setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
    }
    [btn addTarget:self action:@selector(buttonTapped:) forControlEvents:UIControlEventTouchUpInside];
    return btn;
}

- (void)waKeyboardChange:(NSNotification *)note {
    CGRect kb = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    CGFloat overlap = MAX(0, CGRectGetMaxY(self.view.bounds) - kb.origin.y);
    self.buttonBottomConstraint.constant = -(overlap + 12);
    [self.view layoutIfNeeded];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (@available(iOS 15.0, *)) {
        UISheetPresentationController *sheet = self.sheetPresentationController;
        if (sheet) {
            sheet.prefersGrabberVisible = YES;
            sheet.preferredCornerRadius = 24;
            sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
        }
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    if ([self isBeingDismissed] && self.onDismiss) self.onDismiss();
}

- (NSString *)currentInputText {
    if (self.secureField) return self.secureField.text ?: @"";
    if (self.textView) return self.textView.text ?: @"";
    return @"";
}

- (void)buttonTapped:(UIButton *)btn {
    if (btn.tag >= 0 && btn.tag < (NSInteger)self.sheetActions.count) {
        WASheetAction *action = self.sheetActions[(NSUInteger)btn.tag];
        self.submittedAction = action;
        NSString *text = [self currentInputText];
        [self.view endEditing:YES];
        [self dismissViewControllerAnimated:YES completion:^{
            if (action.handler) action.handler(text);
        }];
    }
}

#pragma mark - 输入

- (void)textViewDidChange:(UITextView *)textView {
    self.placeholderLabel.hidden = textView.text.length > 0;
    // 自适应高度：单行起，最多 240，超出则内部滚动
    CGSize fit = [textView sizeThatFits:CGSizeMake(CGRectGetWidth(textView.bounds), CGFLOAT_MAX)];
    CGFloat h = MIN(MAX(56, fit.height + 4), 240);
    if (fabs(self.textHeightConstraint.constant - h) > 0.5) {
        self.textHeightConstraint.constant = h;
        textView.scrollEnabled = (fit.height + 4 > 240);
    }
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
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
    UIViewController *top = presenting;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) top = top.presentedViewController;
    WAFluidSheetViewController *sheet = [[WAFluidSheetViewController alloc] initWithTitle:title
                                                                                   message:message
                                                                                 textValue:textValue
                                                                                    secure:secure
                                                                               placeholder:placeholder
                                                                                    actions:actions];
    sheet.modalPresentationStyle = UIModalPresentationPageSheet;
    [top presentViewController:sheet animated:!WAReduceMotion() completion:nil];
    if (@available(iOS 16.0, *)) {
        UISheetPresentationController *pc = sheet.sheetPresentationController;
        if (pc) {
            if (textValue == nil && message.length < 500) {
                pc.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:nil resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) {
                    return 300;
                }]];
            } else {
                pc.detents = @[[UISheetPresentationControllerDetent largeDetent]];
            }
        }
    }
}

+ (void)presentEditorFrom:(UIViewController *)vc
                    title:(NSString *)title
                  message:(NSString *)message
              initialText:(NSString *)initialText
              placeholder:(NSString *)placeholder
                   secure:(BOOL)secure
                   onSave:(void (^)(NSString *))onSave {
    WASheetAction *save = [[WASheetAction alloc] initWithTitle:@"保存" primary:YES handler:^(NSString *s) {
        if (onSave) onSave(s ?: @"");
    }];
    WASheetAction *cancel = [[WASheetAction alloc] initWithTitle:@"取消" primary:NO handler:nil];
    [self presentFrom:vc title:title message:message textValue:(initialText ?: @"") secure:secure
          placeholder:placeholder actions:@[cancel, save]];
}

@end
