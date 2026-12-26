#import "WAPrefix.h"

@interface WASheetAction : NSObject
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, assign, readonly) BOOL primary;
@property (nonatomic, copy, readonly) void (^handler)(NSString *inputText);
- (instancetype)initWithTitle:(NSString *)title primary:(BOOL)primary handler:(void (^)(NSString *inputText))handler;
@end

@interface WAFluidSheetViewController : UIViewController
- (instancetype)initWithTitle:(NSString *)title
                      message:(NSString *)message
                    textValue:(NSString *)textValue
                       secure:(BOOL)secure
                 placeholder:(NSString *)placeholder
                      actions:(NSArray<WASheetAction *> *)actions;
@property (nonatomic, strong, readonly) UILabel *messageLabel;
@property (nonatomic, copy) void (^onDismiss)(void);
@end

@interface WASheetUI : NSObject
+ (void)presentFrom:(UIViewController *)vc
              title:(NSString *)title
            message:(NSString *)message
          textValue:(NSString *)textValue
             secure:(BOOL)secure
        placeholder:(NSString *)placeholder
            actions:(NSArray<WASheetAction *> *)actions;
+ (void)presentEditorFrom:(UIViewController *)vc
                    title:(NSString *)title
                  message:(NSString *)message
              initialText:(NSString *)initialText
              placeholder:(NSString *)placeholder
                   secure:(BOOL)secure
                   onSave:(void (^)(NSString *text))onSave;
@end
