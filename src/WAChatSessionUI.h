#import "WAPrefix.h"

// 聊天窗口内的「当前聊天设置」面板：所有仅对当前会话生效的设置都在这里操作
@interface WAChatSessionViewController : UITableViewController
@property (nonatomic, copy) NSString *session;
@property (nonatomic, copy) void (^onChange)(void);
- (instancetype)initWithSession:(NSString *)session;
@end
