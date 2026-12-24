#import <Foundation/Foundation.h>
#include <assert.h>
#include <errno.h>
#include <sys/wait.h>
#include <unistd.h>

static BOOL interruptRead;
static BOOL interruptWait;

static ssize_t FixtureRead(int fd, void *buffer, size_t count) {
    if (interruptRead) {
        interruptRead = NO;
        errno = EINTR;
        return -1;
    }
    return read(fd, buffer, count);
}

static pid_t FixtureWaitpid(pid_t pid, int *status, int options) {
    if (interruptWait) {
        interruptWait = NO;
        errno = EINTR;
        return -1;
    }
    return waitpid(pid, status, options);
}

#define read FixtureRead
#define waitpid FixtureWaitpid
#import "../src/common/MCPProcessUtil.m"
#undef waitpid
#undef read

int main(void) {
    @autoreleasepool {
        NSData *data = nil;
        BOOL truncated = YES;
        int status = -1;
        NSString *error = nil;
        NSArray *args = @[@"%s", @"abcd"];
        NSData *expected = [@"abcd" dataUsingEncoding:NSUTF8StringEncoding];

        assert(MCPRunProcessData(@"/usr/bin/printf", args, nil, 2, 4, &data, &truncated, &status, &error));
        assert(!error && status == 0 && !truncated && [data isEqual:expected]);
        assert(MCPRunProcessData(@"/usr/bin/printf", args, nil, 2, 3, &data, &truncated, &status, &error));
        assert(!error && status == 0 && truncated && data.length == 3);

        assert(MCPRunProcessData(@"/usr/bin/true", @[], nil, 2, 0, &data, &truncated, &status, &error));
        assert(!error && status == 0 && !truncated && data.length == 0);
        assert(MCPRunProcessData(@"/usr/bin/printf", args, nil, 2, 0, &data, &truncated, &status, &error));
        assert(!error && status == 0 && truncated && data.length == 0);

        NSString *twoBuffers = [@"" stringByPaddingToLength:8192 withString:@"a" startingAtIndex:0];
        NSArray *longArgs = @[@"%s", twoBuffers];
        assert(MCPRunProcessData(@"/usr/bin/printf", longArgs, nil, 2, 8192, &data, &truncated, &status, &error));
        assert(!error && status == 0 && !truncated && data.length == 8192);
        assert(MCPRunProcessData(@"/usr/bin/printf", longArgs, nil, 2, 4096, &data, &truncated, &status, &error));
        assert(!error && status == 0 && truncated && data.length == 4096);

        NSString *output = nil;
        assert(MCPRunProcess(@"/usr/bin/printf", args, nil, 2, 4, &output, &status, &error));
        assert(!error && status == 0 && [output isEqual:@"abcd"]);
        assert(MCPRunProcess(@"/usr/bin/printf", args, nil, 2, 3, &output, &status, &error));
        assert(!error && status == 0 && [output isEqual:@"abc\n... (output truncated)"]);

        assert(MCPRunProcess(@"/usr/bin/false", @[], nil, 2, 20, &output, &status, &error));
        assert(!error && status == 1 && [output isEqual:@""]);
        interruptRead = YES;
        interruptWait = YES;
        assert(MCPRunProcessData(@"/usr/bin/printf", args, nil, 2, 4, &data, &truncated, &status, &error));
        assert(!interruptRead && !interruptWait);
        assert(!error && status == 0 && !truncated && [data isEqual:expected]);
        puts("PASS process capture exact limit, truncation, zero budget, exit status, and interrupted I/O");
    }
}
