#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include <stdio.h>

static BOOL failRotation;

static int FixtureRename(const char *oldPath, const char *newPath) {
    if (failRotation) {
        errno = EIO;
        return -1;
    }
    return rename(oldPath, newPath);
}

#define rename FixtureRename
#import "../src/common/MCPLogger.m"
#undef rename

static NSString *testDirectory;

@interface FixtureLogger : MCPLogger
@end

@implementation FixtureLogger
+ (BOOL)isDebugLoggingEnabled { return YES; }
+ (NSString *)logDirectoryPath { return testDirectory; }
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        assert(argc == 2);
        testDirectory = [NSString stringWithUTF8String:argv[1]];

        NSString *prefix = [@"" stringByPaddingToLength:4095 withString:@"a" startingAtIndex:0];
        [FixtureLogger logMessage:[prefix stringByAppendingString:@"💡tail"]];
        dispatch_sync(MCPLoggerQueue(), ^{});
        NSString *logPath = [FixtureLogger logFilePath];
        NSString *first = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:NULL];
        NSString *truncated = [prefix stringByAppendingString:@"...<truncated>"];
        assert([first containsString:truncated]);
        assert(![first containsString:@"tail"]);

        NSString *combining = [prefix stringByAppendingString:@"e\u0301tail"];
        [FixtureLogger logMessage:combining];
        [FixtureLogger logMessage:[prefix stringByAppendingString:@"b💡tail"]];
        [FixtureLogger logMessage:@"line\r\nbreak"];
        dispatch_sync(MCPLoggerQueue(), ^{});
        NSString *all = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:NULL];
        assert([all componentsSeparatedByString:truncated].count == 3);
        assert([all containsString:[prefix stringByAppendingString:@"b...<truncated>"]]);
        assert([all containsString:@"line  break\n"]);
        NSString *archivePath = [FixtureLogger previousLogFilePath];
        NSData *archive = [@"previous archive" dataUsingEncoding:NSUTF8StringEncoding];
        assert([archive writeToFile:archivePath atomically:YES]);
        NSMutableData *fullLog = [NSMutableData dataWithLength:MCPLoggerMaxBytes];
        assert([fullLog writeToFile:logPath atomically:YES]);

        failRotation = YES;
        [FixtureLogger logMessage:@"rotation failed"];
        dispatch_sync(MCPLoggerQueue(), ^{});
        assert([[NSData dataWithContentsOfFile:archivePath] isEqual:archive]);
        assert([[FixtureLogger lastLogError] containsString:@"rotate failed"]);

        failRotation = NO;
        NSData *activeBeforeRetry = [NSData dataWithContentsOfFile:logPath];
        [FixtureLogger logMessage:@"rotation recovered"];
        dispatch_sync(MCPLoggerQueue(), ^{});
        assert([[NSData dataWithContentsOfFile:archivePath] isEqual:activeBeforeRetry]);
        NSString *active = [NSString stringWithContentsOfFile:logPath encoding:NSUTF8StringEncoding error:NULL];
        assert([active containsString:@"rotation recovered"]);
        assert(![FixtureLogger lastLogError]);
        puts("PASS debug log Unicode boundaries, one-line formatting, and rotation recovery");
    }
}
