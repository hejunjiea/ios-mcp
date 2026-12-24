#import "../src/filesystem/FileSystemManager.h"
#import "../src/common/MCPLogger.h"
#import "../src/common/MCPProcessUtil.h"
#include <assert.h>

NSString *MCPResolvedJailbreakPath(NSString *path) { return path; }

@implementation MCPLogger
+ (void)log:(NSString *)format, ... {}
@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        assert(argc == 2);
        NSString *directory = [NSString stringWithUTF8String:argv[1]];
        NSString *path = [directory stringByAppendingPathComponent:@"fixture.dat"];
        FileSystemManager *manager = [FileSystemManager sharedInstance];
        NSString *error = nil;
        NSData *original = [@"保留原文" dataUsingEncoding:NSUTF8StringEncoding];
        assert([original writeToFile:path atomically:YES]);

        for (NSString *invalid in @[@"d!GVzdA==", @"***"]) {
            assert(![manager writeFileAtPath:path content:invalid encoding:@"base64" error:&error]);
            assert([error containsString:@"base64"]);
            assert([[NSData dataWithContentsOfFile:path] isEqual:original]);
        }
        assert(![manager writeFileAtPath:path content:@"replacement" encoding:@"utf16" error:&error]);
        assert([error containsString:@"encoding"]);
        assert([[NSData dataWithContentsOfFile:path] isEqual:original]);

        NSDictionary *binary = [manager writeFileAtPath:path content:@"AP8=\r\n" encoding:@"base64" error:&error];
        const unsigned char wanted[] = {0, 0xff};
        assert(!error && [binary[@"bytes_written"] isEqual:@2]);
        assert([[NSData dataWithContentsOfFile:path] isEqual:[NSData dataWithBytes:wanted length:sizeof(wanted)]]);

        NSDictionary *text = [manager writeFileAtPath:path content:@"保留原文" encoding:nil error:&error];
        assert(!error && [text[@"bytes_written"] isEqual:@(original.length)]);
        assert([[NSData dataWithContentsOfFile:path] isEqual:original]);

        NSDictionary *empty = [manager writeFileAtPath:path content:@"" encoding:@"base64" error:&error];
        assert(!error && [empty[@"bytes_written"] isEqual:@0]);
        assert([NSData dataWithContentsOfFile:path].length == 0);
        puts("PASS write-file encoding, binary and text round trips, and preservation on invalid input");
    }
}
