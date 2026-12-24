#!/usr/bin/env python3
"""Exercise production text dispatch with host doubles and no HID events."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

PREFIX = r'''
#import <Foundation/Foundation.h>
#include <assert.h>
#include <unistd.h>
static NSUInteger dispatchedChunks;
static NSUInteger failAt;
static NSUInteger fallbackCalls;
static BOOL pretendTimedOut;

static NSArray<NSString *> *textChunks(NSString *text, NSUInteger chunkSize) {
    NSMutableArray *chunks = [NSMutableArray array];
    for (NSUInteger offset = 0; offset < text.length; offset += chunkSize) {
        [chunks addObject:[text substringWithRange:NSMakeRange(offset, MIN(chunkSize, text.length - offset))]];
    }
    return chunks;
}

static pid_t frontmostTextTargetPid(void) { return 1; }

@interface TextInputManager : NSObject
+ (instancetype)sharedInstance;
- (void)inputText:(NSString *)text completion:(void (^)(BOOL, NSString *))completion;
- (void)typeText:(NSString *)text delayMs:(NSTimeInterval)delayMs completion:(void (^)(BOOL, NSString *))completion;
@end

@implementation TextInputManager {
    dispatch_queue_t _inputQueue;
}
+ (instancetype)sharedInstance { return [self new]; }
- (instancetype)init {
    self = [super init];
    if (self) _inputQueue = dispatch_queue_create("text-input-test", DISPATCH_QUEUE_SERIAL);
    return self;
}
- (BOOL)dispatchUnicodeTextChunk:(NSString *)chunk targetPid:(pid_t)pid error:(NSString **)error {
    return ++dispatchedChunks != failAt;
}
- (BOOL)typeTextViaHID:(NSString *)text delayMs:(NSTimeInterval)delayMs {
    fallbackCalls++;
    return YES;
}
'''

SERVER_PREFIX = r'''
@end
static BOOL MCPStringFromArgs(NSDictionary *args, NSString *key, BOOL required, NSString **value, NSString **error) {
    *value = args[key];
    return YES;
}
static BOOL MCPNumberFromArgs(NSDictionary *args, NSString *key, double fallback, BOOL required, double *value, NSString **error) {
    *value = args[key] ? [args[key] doubleValue] : fallback;
    return YES;
}
static intptr_t testSemaphoreWait(dispatch_semaphore_t sem, dispatch_time_t deadline) {
    return pretendTimedOut ? 1 : dispatch_semaphore_wait(sem, deadline);
}
#define dispatch_semaphore_wait testSemaphoreWait
@interface TextInputRoute : NSObject
- (NSDictionary *)executeInputText:(id)reqId args:(NSDictionary *)args;
- (NSDictionary *)executeTypeText:(id)reqId args:(NSDictionary *)args;
@end
@implementation TextInputRoute
- (NSDictionary *)mcpError:(id)reqId code:(NSInteger)code message:(NSString *)message {
    return @{@"isError": @YES, @"message": message};
}
- (NSDictionary *)mcpSuccess:(id)reqId text:(NSString *)text {
    return @{@"isError": @NO, @"message": text};
}
- (NSDictionary *)mcpSuccess:(id)reqId text:(NSString *)text isError:(BOOL)isError {
    return @{@"isError": @(isError), @"message": text};
}
'''

SUFFIX = r'''
@end
#undef dispatch_semaphore_wait
int main(void) {
    @autoreleasepool {
        TextInputManager *manager = [TextInputManager new];
        NSString *text = [@"" stringByPaddingToLength:65 withString:@"a" startingAtIndex:0];
        for (NSNumber *bulk in @[@YES, @NO]) {
            for (NSNumber *failure in @[@0, @1, @2]) {
                failAt = failure.unsignedIntegerValue;
                dispatchedChunks = fallbackCalls = 0;
                dispatch_semaphore_t sem = dispatch_semaphore_create(0);
                void (^completion)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
                    assert(success == (failAt != 2));
                    assert(fallbackCalls == (failAt == 1 ? 1 : 0));
                    if (failAt == 2) {
                        assert([message containsString:@"partially dispatched"]);
                    }
                    dispatch_semaphore_signal(sem);
                };
                if (bulk.boolValue) [manager inputText:text completion:completion];
                else [manager typeText:text delayMs:1 completion:completion];
                assert(dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC)) == 0);
            }
        }
        TextInputRoute *route = [TextInputRoute new];
        NSDictionary *args = @{@"text": @"", @"delay_ms": @1};
        pretendTimedOut = YES;
        for (NSDictionary *result in @[[route executeInputText:@1 args:args], [route executeTypeText:@2 args:args]]) {
            assert([result[@"isError"] boolValue]);
            assert([result[@"message"] containsString:@"may still complete"]);
        }
    }
    puts("PASS bulk and per-character Unicode success, initial fallback, partial dispatch, and route timeout reporting");
}
'''

def main():
    production = (ROOT / "src/input/TextInputManager.m").read_text()
    start = production.index("- (BOOL)sendTextUsingUnicodeHID:")
    end = production.index("#pragma mark - Special Key Press", start)
    server = (ROOT / "src/core/MCPServer.m").read_text()
    route_start = server.index("- (NSDictionary *)executeInputText:", server.index("#pragma mark - Text Input Execution"))
    route_end = server.index("- (NSDictionary *)executePressKey:", route_start)
    with tempfile.TemporaryDirectory(prefix="ios-mcp-text-input-") as work:
        fixture = Path(work) / "fixture.m"
        runner = Path(work) / "fixture"
        fixture.write_text(PREFIX + production[start:end] + SERVER_PREFIX + server[route_start:route_end] + SUFFIX)
        subprocess.run(
            ["xcrun", "clang", "-fobjc-arc", "-fblocks", "-framework", "Foundation", str(fixture), "-o", str(runner)],
            check=True,
        )
        subprocess.run([str(runner)], check=True, cwd=work)


if __name__ == "__main__":
    main()
