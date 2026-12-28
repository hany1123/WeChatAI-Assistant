#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
#import <dlfcn.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <execinfo.h>

#define WARG_LOG(fmt, ...) NSLog(@"[WARiskGuard] " fmt, ##__VA_ARGS__)

static inline NSString *WARGDiagFilePath(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/WARiskGuard/diag.txt"];
}

static inline void WARGDiagLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *body = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"[%@][RiskGuard] %@\n", [df stringFromDate:[NSDate date]], body];
    NSString *path = WARGDiagFilePath();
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
    if (cur.length > 49152) {
        NSString *tail = [cur substringFromIndex:cur.length - 36864];
        [tail writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}
