#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <time.h>
#import <objc/runtime.h>
#import <objc/message.h>

// 编译期声明宿主动态接口，不提供实现，由运行时消息派发到宿主类
@interface NSObject (WADynamicHostAccess)
+ (id)defaultCenter;
- (id)getService:(Class)cls;
- (void)setM_nsFromUsr:(NSString *)v;
- (void)setM_nsToUsr:(NSString *)v;
- (void)setM_nsContent:(NSString *)v;
- (void)setM_uiCreateTime:(unsigned int)v;
- (void)setM_uiStatus:(unsigned int)v;
- (void)AddMsg:(NSString *)session MsgWrap:(id)wrap;
@end

#define WA_LOG(fmt, ...) NSLog(@"[WAAI] " fmt, ##__VA_ARGS__)

static inline NSString *WAStringOrEmpty(id obj) {
    if (!obj || obj == [NSNull null]) return @"";
    if ([obj isKindOfClass:[NSString class]]) return obj;
    return [obj description];
}

static inline NSString *WAConfigFilePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WeChatAI/config.json"];
}

static inline NSString *WAHistoryDirPath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WeChatAI/history"];
}

static inline NSString *WAFileNameFromSession(NSString *session) {
    NSMutableString *s = [NSMutableString string];
    for (NSUInteger i = 0; i < session.length; i++) {
        unichar c = [session characterAtIndex:i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-') {
            [s appendFormat:@"%C", c];
        } else {
            [s appendString:@"_"];
        }
    }
    return s.length > 80 ? [s substringToIndex:80] : s;
}
