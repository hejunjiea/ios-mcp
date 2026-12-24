#import "../src/logs/LogManager.h"
#import "../src/common/MCPLogger.h"
#import "../src/common/MCPProcessUtil.h"
#import <objc/runtime.h>
#include <assert.h>
#include <fcntl.h>
#include <sys/stat.h>

static NSData *fixtureOutput;
static BOOL fixtureTruncated;
static int fixtureExit;
static NSString *fixtureCrashDirectory;

static NSString *fixtureOriginal;
static BOOL fixtureListDenied;
static NSString *fixtureDeniedFile;
static NSString * const rawCrashDirectory = @"/var/mobile/Library/Logs/CrashReporter";

static NSString *FixturePath(NSString *path) {
    if ([path isEqualToString:rawCrashDirectory] ||
        [path hasPrefix:[rawCrashDirectory stringByAppendingString:@"/"]]) {
        return [fixtureOriginal stringByAppendingString:[path substringFromIndex:rawCrashDirectory.length]];
    }
    return path;
}

@implementation NSFileManager (CrashListingFixture)
- (NSDictionary *)fixtureAttributes:(NSString *)path error:(NSError **)error {
    if ([path isEqualToString:fixtureDeniedFile]) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                               code:NSFileReadNoPermissionError userInfo:nil];
        return nil;
    }
    return [self fixtureAttributes:FixturePath(path) error:error];
}
- (NSArray *)fixtureContents:(NSString *)path error:(NSError **)error {
    if (fixtureListDenied && [path isEqualToString:fixtureCrashDirectory]) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain
                                               code:NSFileReadNoPermissionError userInfo:nil];
        return nil;
    }
    return [self fixtureContents:FixturePath(path) error:error];
}
@end

@implementation NSString (CrashReadFixture)
+ (NSString *)fixtureRead:(NSString *)path encoding:(NSStringEncoding)encoding error:(NSError **)error {
    return [self fixtureRead:FixturePath(path) encoding:encoding error:error];
}
@end

static void ToggleCrashFixture(void) {
    method_exchangeImplementations(class_getClassMethod(NSString.class, @selector(stringWithContentsOfFile:encoding:error:)),
                                   class_getClassMethod(NSString.class, @selector(fixtureRead:encoding:error:)));
    Class cls = NSFileManager.class;
    method_exchangeImplementations(class_getInstanceMethod(cls, @selector(attributesOfItemAtPath:error:)),
                                   class_getInstanceMethod(cls, @selector(fixtureAttributes:error:)));
    method_exchangeImplementations(class_getInstanceMethod(cls, @selector(contentsOfDirectoryAtPath:error:)),
                                   class_getInstanceMethod(cls, @selector(fixtureContents:error:)));
}

NSString *MCPResolvedJailbreakPath(NSString *path) {
    if ([path isEqualToString:@"/var/mobile/Library/Logs/CrashReporter"] && fixtureCrashDirectory) {
        return fixtureCrashDirectory;
    }
    if ([path hasPrefix:[rawCrashDirectory stringByAppendingString:@"/"]]) {
        return [fixtureCrashDirectory stringByAppendingPathComponent:path.lastPathComponent];
    }
    if (fixtureCrashDirectory && [path hasPrefix:[fixtureCrashDirectory stringByAppendingString:@"/"]]) return path;
    return @"/usr/bin/true";
}
NSDictionary *MCPJailbreakEnvironment(void) { return @{}; }

BOOL MCPRunProcessData(NSString *path, NSArray *args, NSDictionary *env, NSTimeInterval timeout,
                       NSUInteger limit, NSData **data, BOOL *truncated, int *status, NSString **error) {
    *data = fixtureOutput;
    *truncated = fixtureTruncated;
    *status = fixtureExit;
    return YES;
}

@implementation MCPLogger
+ (void)log:(NSString *)format, ... {}
@end

static NSDictionary *capture(NSString **error) {
    return [[LogManager sharedInstance] syslogWithProcess:nil level:nil lastSeconds:1 maxLines:4 error:error];
}

int main(void) {
    @autoreleasepool {
        NSString *error = nil;
        fixtureOutput = [@"{\"_summary\":true,\"count\":0,\"truncated\":false}\n" dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *empty = capture(&error);
        assert(empty && !error && [empty[@"count"] isEqual:@0] && [empty[@"truncated"] isEqual:@NO]);

        NSMutableData *partial = [[@"{\"message\":\"中文 💡\"}\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
        const unsigned char cut[] = {'{', '"', 0xf0, 0x9f};
        [partial appendBytes:cut length:sizeof(cut)];
        fixtureOutput = partial;
        fixtureTruncated = YES;
        NSDictionary *limited = capture(&error);
        assert(limited && !error && [limited[@"truncated"] isEqual:@YES]);
        assert([limited[@"entries"][0][@"message"] isEqual:@"中文 💡"]);

        fixtureTruncated = NO;
        fixtureOutput = [@"{\"message\":\"line limit\"}\n{\"_summary\":true,\"count\":1,\"truncated\":true}\n" dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *lineLimited = capture(&error);
        assert(lineLimited && !error && [lineLimited[@"truncated"] isEqual:@YES]);

        fixtureOutput = [NSData data];
        assert(!capture(&error) && [error containsString:@"summary"]);

        fixtureExit = 4;
        fixtureOutput = [@"{\"_error\":\"unavailable\"}\n" dataUsingEncoding:NSUTF8StringEncoding];
        assert(!capture(&error) && [error isEqual:@"unavailable"]);
        fixtureOutput = [@"helper failed\n" dataUsingEncoding:NSUTF8StringEncoding];
        assert(!capture(&error) && [error containsString:@"4"]);

        fixtureOutput = [@"{\"message\":\"first\"}\n" dataUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *crashed = capture(&error);
        assert(crashed && !error && [crashed[@"truncated"] isEqual:@YES]);

        NSFileManager *fm = NSFileManager.defaultManager;
        fixtureCrashDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
        assert([fm createDirectoryAtPath:fixtureCrashDirectory withIntermediateDirectories:NO attributes:nil error:NULL]);
        NSString *file = [fixtureCrashDirectory stringByAppendingPathComponent:@"Example.ips"];
        NSData *body = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
        assert([body writeToFile:file atomically:YES]);
        NSString *directory = [fixtureCrashDirectory stringByAppendingPathComponent:@"NotAFile.ips"];
        assert([fm createDirectoryAtPath:directory withIntermediateDirectories:NO attributes:nil error:NULL]);
        NSString *alias = [fixtureCrashDirectory stringByAppendingPathComponent:@"Alias.crash"];
        assert([fm createSymbolicLinkAtPath:alias withDestinationPath:file error:NULL]);

        NSDictionary *recent = [[LogManager sharedInstance] crashLogsForBundleId:nil limit:10 error:&error];
        assert(!error && [recent[@"count"] isEqual:@1]);
        assert([recent[@"reports"][0][@"name"] isEqual:@"Example.ips"]);
        assert([recent[@"reports"][0][@"size"] isEqual:@(body.length)]);
        NSString *newer = [fixtureCrashDirectory stringByAppendingPathComponent:@"Newer.ips"];
        assert([body writeToFile:newer atomically:YES]);
        const struct timespec earlierTimes[] = {{1700000000, 1}, {1700000000, 100000000}};
        const struct timespec laterTimes[] = {{1700000000, 1}, {1700000000, 900000000}};
        assert(utimensat(AT_FDCWD, file.fileSystemRepresentation, earlierTimes, 0) == 0);
        assert(utimensat(AT_FDCWD, newer.fileSystemRepresentation, laterTimes, 0) == 0);
        recent = [[LogManager sharedInstance] crashLogsForBundleId:nil limit:1 error:&error];
        assert(!error && [recent[@"reports"][0][@"name"] isEqual:@"Newer.ips"]);
        assert([recent[@"reports"][0][@"date"] isEqual:@1700000000]);
        assert(utimensat(AT_FDCWD, file.fileSystemRepresentation, laterTimes, 0) == 0);
        assert(utimensat(AT_FDCWD, newer.fileSystemRepresentation, earlierTimes, 0) == 0);
        recent = [[LogManager sharedInstance] crashLogsForBundleId:nil limit:1 error:&error];
        assert(!error && [recent[@"reports"][0][@"name"] isEqual:@"Example.ips"]);
        fixtureOriginal = [fixtureCrashDirectory stringByAppendingString:@"-raw"];
        assert([fm createDirectoryAtPath:fixtureOriginal withIntermediateDirectories:NO attributes:nil error:NULL]);
        NSString *rawFile = [fixtureOriginal stringByAppendingPathComponent:@"Coverage.ips"];
        assert([fm moveItemAtPath:file toPath:rawFile error:NULL]);
        assert([fm removeItemAtPath:newer error:NULL]);
        assert([fm removeItemAtPath:directory error:NULL]);
        assert([fm removeItemAtPath:alias error:NULL]);
        ToggleCrashFixture();
        recent = [[LogManager sharedInstance] crashLogsForBundleId:@"Coverage" limit:10 error:&error];
        assert(!error && [recent[@"count"] isEqual:@1]);
        assert([recent[@"reports"][0][@"path"] isEqual:[rawCrashDirectory stringByAppendingPathComponent:@"Coverage.ips"]]);
        NSArray *directories = recent[@"directory_status"];
        assert([directories[0][@"status"] isEqual:@"listed"] && [directories[0][@"exists"] isEqual:@YES]);
        assert([directories[1][@"status"] isEqual:@"listed"]);
        assert([directories[1][@"requested_path"] isEqual:rawCrashDirectory]);
        assert([directories[1][@"path"] isEqual:rawCrashDirectory]);

        NSString *hardLink = [fixtureCrashDirectory stringByAppendingPathComponent:@"Coverage.alias.crash"];
        assert([fm linkItemAtPath:rawFile toPath:hardLink error:NULL]);
        recent = [[LogManager sharedInstance] crashLogsForBundleId:@"Coverage" limit:1 error:&error];
        assert([recent[@"total_matched"] isEqual:@1] && [recent[@"truncated"] isEqual:@NO]);
        assert([recent[@"count"] isEqual:@1]);

        fixtureListDenied = YES;
        assert([body writeToFile:[fixtureOriginal stringByAppendingPathComponent:@"Coverage.second.ips"] atomically:YES]);
        recent = [[LogManager sharedInstance] crashLogsForBundleId:@"Coverage" limit:1 error:&error];
        assert(!error && [recent[@"count"] isEqual:@1]);
        assert([recent[@"total_matched"] isEqual:@2] && [recent[@"truncated"] isEqual:@YES]);
        directories = recent[@"directory_status"];
        assert([directories[0][@"status"] isEqual:@"unreadable"] && directories[0][@"error"]);
        assert([directories[1][@"status"] isEqual:@"listed"]);
        BOOL directoryPartial = [recent[@"partial"] isEqual:@YES];
        fixtureListDenied = NO;
        assert([fm removeItemAtPath:hardLink error:NULL]);
        fixtureDeniedFile = [rawCrashDirectory stringByAppendingPathComponent:@"Coverage.second.ips"];
        NSString *mappedFile = [fixtureCrashDirectory stringByAppendingPathComponent:@"Coverage.ips"];
        assert([@"mapped" writeToFile:mappedFile atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        recent = [[LogManager sharedInstance] crashLogsForBundleId:@"Coverage" limit:10 error:&error];
        LogManager *manager = [LogManager sharedInstance];
        NSString *rawPath = [rawCrashDirectory stringByAppendingPathComponent:@"Coverage.ips"];
        BOOL rawRead = NO, mappedRead = NO;
        for (NSDictionary *report in recent[@"reports"]) {
            NSString *path = report[@"path"];
            if (![path isEqualToString:rawPath] && ![path isEqualToString:mappedFile]) continue;
            NSDictionary *read = [manager crashLogContentAtPath:path error:&error];
            assert(!error && [read[@"path"] isEqual:path]);
            if ([path isEqual:rawPath]) rawRead = [read[@"content"] isEqual:@"{}"];
            else mappedRead = [read[@"content"] isEqual:@"mapped"];
        }
        assert([fm removeItemAtPath:rawFile error:NULL]);
        BOOL missingReadFails = ![manager crashLogContentAtPath:rawPath error:&error] && error.length;
        NSArray *fileErrors = recent[@"file_errors"];
        BOOL filePartial = [recent[@"partial"] isEqual:@YES] && fileErrors.count == 1 &&
            [fileErrors[0][@"path"] isEqual:fixtureDeniedFile] &&
            [fileErrors[0][@"error"][@"code"] isEqual:@(NSFileReadNoPermissionError)] &&
            [recent[@"total_matched"] isEqual:@2] && [recent[@"truncated"] isEqual:@NO];
        if (!rawRead || !mappedRead || !missingReadFails || !directoryPartial || !filePartial) {
            fprintf(stderr, "Crash review regression: raw=%d mapped=%d missing=%d directoryPartial=%d filePartial=%d\n",
                    rawRead, mappedRead, missingReadFails, directoryPartial, filePartial);
            ToggleCrashFixture();
            [fm removeItemAtPath:fixtureOriginal error:NULL];
            [fm removeItemAtPath:fixtureCrashDirectory error:NULL];
            return 1;
        }
        ToggleCrashFixture();
        assert([fm removeItemAtPath:fixtureOriginal error:NULL]);
        assert([fm removeItemAtPath:fixtureCrashDirectory error:NULL]);
        puts("PASS log capture and regular-file crash report listing");
    }
}
