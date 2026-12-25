#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <time.h>
#include <stdarg.h>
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

static inline NSString *WADiagFilePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WeChatAI/diag.txt"];
}

static inline void WADiagLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], body];
    NSString *path = WADiagFilePath();
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
    if (fh) {
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    } else {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    NSString *cur = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (cur.length > 32768) {
        NSString *tail = [cur substringFromIndex:cur.length - 24576];
        [tail writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

static inline NSString *WADiagReadTail(void) {
    NSString *path = WADiagFilePath();
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    if (!text.length) return @"暂无诊断记录";
    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    if (lines.count > 25) lines = [lines subarrayWithRange:NSMakeRange(lines.count - 25, 25)];
    return [lines componentsJoinedByString:@"\n"];
}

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
