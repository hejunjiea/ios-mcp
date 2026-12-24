#import "LogManager.h"
#import "MCPProcessUtil.h"
#import "MCPLogger.h"
#include <string.h>

#define LOG_LOG(fmt, ...) [MCPLogger log:@"[LogManager] " fmt, ##__VA_ARGS__]

static const NSInteger kLogDefaultMaxLines = 500;
static const NSInteger kLogHardMaxLines = 5000;
static const NSInteger kLogDefaultSeconds = 5;
static const NSInteger kLogMaxSeconds = 60;
static const NSInteger kCrashDefaultLimit = 30;

// Crash report directories (resolved through the jailbreak prefix at call time).
static NSArray<NSString *> *LogCrashDirectories(void) {
    return @[
        @"/var/mobile/Library/Logs/CrashReporter",
        @"/var/mobile/Library/Logs/CrashReporter/Retired",
        @"/Library/Logs/CrashReporter"
    ];
}

@implementation LogManager

+ (instancetype)sharedInstance {
    static LogManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[LogManager alloc] init];
    });
    return instance;
}

#pragma mark - Syslog (OSLogStore, in-process)

#pragma mark - Syslog (live stream via mcp-logreader helper)

// Reads the unified system log by spawning the bundled mcp-logreader helper, which
// connects to diagnosticd's live event stream (the same mechanism Console.app uses)
// via OSLogEventLiveStream. The helper carries the com.apple.private.logging.stream
// entitlement, so it can read ALL processes' logs — not just the MCP host's.
//
// This is a LIVE capture: it collects events arriving during a `lastSeconds` window,
// not historical logs. `process` filters by process name, `level` by error/fault.
- (NSDictionary *)syslogWithProcess:(NSString *)process
                              level:(NSString *)level
                        lastSeconds:(NSInteger)lastSeconds
                           maxLines:(NSInteger)maxLines
                              error:(NSString **)error {
    if (error) *error = nil;
    if (maxLines <= 0) maxLines = kLogDefaultMaxLines;
    if (maxLines > kLogHardMaxLines) maxLines = kLogHardMaxLines;
    if (lastSeconds <= 0) lastSeconds = kLogDefaultSeconds;
    if (lastSeconds > kLogMaxSeconds) lastSeconds = kLogMaxSeconds;

    NSString *helper = MCPResolvedJailbreakPath(@"/usr/bin/mcp-logreader");
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:helper]) {
        if (error) *error = @"mcp-logreader helper not installed";
        return nil;
    }

    NSMutableArray<NSString *> *args = [NSMutableArray array];
    [args addObject:@"--seconds"]; [args addObject:[NSString stringWithFormat:@"%ld", (long)lastSeconds]];
    [args addObject:@"--max-lines"]; [args addObject:[NSString stringWithFormat:@"%ld", (long)maxLines]];
    if (process.length) { [args addObject:@"--process"]; [args addObject:process]; }
    if (level.length && ![level isEqualToString:@"all"]) { [args addObject:@"--level"]; [args addObject:level]; }

    // Allow the helper its full capture window plus margin.
    NSTimeInterval timeout = (NSTimeInterval)lastSeconds + 10.0;
    NSData *output = nil;
    BOOL captureTruncated = NO;
    NSString *runError = nil;
    int exitCode = -1;
    BOOL finished = MCPRunProcessData(helper,
                                      args,
                                      MCPJailbreakEnvironment(),
                                      timeout,
                                      4 * 1024 * 1024,
                                      &output,
                                      &captureTruncated,
                                      &exitCode,
                                      &runError);
    if (!finished) {
        if (error) *error = runError.length ? runError : @"mcp-logreader timed out";
        LOG_LOG(@"syslog helper failed: %@", runError ?: @"-");
        return nil;
    }

    // Decode each line independently so a byte cap cutting a UTF-8 character
    // cannot corrupt complete entries before it.
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSDictionary *summary = nil;
    NSString *helperError = nil;
    const uint8_t *bytes = output.bytes;
    for (NSUInteger offset = 0; offset < output.length;) {
        const uint8_t *line = bytes + offset;
        const uint8_t *newline = memchr(line, '\n', output.length - offset);
        NSUInteger length = newline ? (NSUInteger)(newline - line) : output.length - offset;
        offset += length + (newline != NULL);
        if (length == 0 || (!newline && captureTruncated)) continue;

        NSData *data = [NSData dataWithBytes:line length:length];
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![obj isKindOfClass:[NSDictionary class]]) continue;
        if ([obj[@"_summary"] isEqual:@YES]) {
            summary = obj;
        } else if ([obj[@"_error"] isKindOfClass:[NSString class]]) {
            helperError = obj[@"_error"];
        } else {
            [entries addObject:obj];
        }
    }

    if (entries.count == 0 && (helperError.length || exitCode != 0 || (!summary && !captureTruncated))) {
        if (error) {
            if (helperError.length) *error = helperError;
            else if (exitCode != 0) *error = [NSString stringWithFormat:@"mcp-logreader exited with status %d", exitCode];
            else *error = @"mcp-logreader returned no capture summary";
        }
        return nil;
    }

    NSNumber *reportedCount = [summary[@"count"] isKindOfClass:[NSNumber class]] ? summary[@"count"] : nil;
    BOOL truncated = captureTruncated || exitCode != 0 || helperError.length || !summary ||
                     [summary[@"truncated"] isEqual:@YES] ||
                     (reportedCount && reportedCount.unsignedIntegerValue != entries.count);

    LOG_LOG(@"syslog ok entries=%lu lastSeconds=%ld process=%@ exit=%d",
            (unsigned long)entries.count, (long)lastSeconds, process ?: @"-", exitCode);
    return @{
        @"entries": entries,
        @"count": @(entries.count),
        @"capture_seconds": @(lastSeconds),
        @"process": process ?: @"",
        @"mode": @"live_stream",
        @"truncated": @(truncated)
    };
}

#pragma mark - Crash logs (direct file access, in-process)

- (NSDictionary *)crashLogsForBundleId:(NSString *)bundleId
                                 limit:(NSInteger)limit
                                 error:(NSString **)error {
    if (error) *error = nil;
    if (limit <= 0) limit = kCrashDefaultLimit;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSMutableArray<NSMutableDictionary *> *reports = [NSMutableArray array];
    NSMutableArray<NSString *> *scanned = [NSMutableArray array];

    NSMutableArray *directoryStatus = [NSMutableArray array];
    NSMutableArray *fileErrors = [NSMutableArray array];
    BOOL partial = NO;
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *dir in LogCrashDirectories()) {
        NSString *resolved = MCPResolvedJailbreakPath(dir);
        NSArray<NSString *> *candidates = [resolved isEqualToString:dir] ? @[dir] : @[resolved, dir];
        for (NSString *candidate in candidates) {
            NSMutableDictionary *status = [@{@"requested_path": dir, @"path": candidate} mutableCopy];
            [directoryStatus addObject:status];

            NSError *directoryError = nil;
            NSDictionary *attributes = [fm attributesOfItemAtPath:candidate error:&directoryError];
            NSArray<NSString *> *names = nil;
            if (!attributes) {
                BOOL missing = [directoryError.domain isEqualToString:NSCocoaErrorDomain] &&
                    (directoryError.code == NSFileNoSuchFileError ||
                     directoryError.code == NSFileReadNoSuchFileError);
                status[@"exists"] = missing ? @NO : NSNull.null;
                status[@"status"] = missing ? @"missing" : @"unreadable";
            } else {
                status[@"exists"] = @YES;
                NSString *type = attributes[NSFileType];
                if ([type isEqualToString:NSFileTypeDirectory] ||
                    [type isEqualToString:NSFileTypeSymbolicLink]) {
                    // Keep the legacy field as a logical directory list, even if listing fails.
                    BOOL isDirectory = [type isEqualToString:NSFileTypeDirectory];
                    if (!isDirectory &&
                        [fm fileExistsAtPath:candidate isDirectory:&isDirectory] && !isDirectory) {
                        status[@"status"] = @"not_dir";
                        continue;
                    }
                    if (isDirectory && ![scanned containsObject:dir]) [scanned addObject:dir];
                    names = [fm contentsOfDirectoryAtPath:candidate error:&directoryError];
                    status[@"status"] = names ? @"listed" : @"unreadable";
                } else {
                    status[@"status"] = @"not_dir";
                }
            }
            if (directoryError) {
                status[@"error"] = @{@"domain": directoryError.domain,
                                     @"code": @(directoryError.code),
                                     @"message": directoryError.localizedDescription};
            }
            if ([status[@"status"] isEqual:@"unreadable"]) partial = YES;
            if (!names) continue;

            for (NSString *name in names) {
                NSString *lower = name.lowercaseString;
                if (![lower hasSuffix:@".ips"] && ![lower hasSuffix:@".crash"]) continue;
                if (bundleId.length && ![name hasPrefix:bundleId]) continue;

                NSString *full = [candidate stringByAppendingPathComponent:name];
                NSError *attributeError = nil;
                NSDictionary<NSFileAttributeKey, id> *attrs = [fm attributesOfItemAtPath:full error:&attributeError];
                if (!attrs) {
                    partial = YES;
                    [fileErrors addObject:@{@"path": full,
                        @"error": @{@"domain": attributeError.domain ?: NSCocoaErrorDomain,
                                    @"code": @(attributeError ? attributeError.code : NSFileReadUnknownError),
                                    @"message": attributeError.localizedDescription ?: @"Cannot read file attributes"}}];
                    continue;
                }
                if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
                NSNumber *filesystem = attrs[NSFileSystemNumber];
                NSNumber *inode = attrs[NSFileSystemFileNumber];
                id key = (filesystem && inode.unsignedLongLongValue)
                    ? (id)@[filesystem, inode] : full.stringByStandardizingPath;
                if ([seen containsObject:key]) continue;
                [seen addObject:key];
                long long size = [attrs[NSFileSize] longLongValue];
                NSDate *mtime = attrs[NSFileModificationDate];

                [reports addObject:[@{
                    @"name": name,
                    @"path": full,
                    @"date": @(mtime ? mtime.timeIntervalSince1970 : 0),
                    @"size": @(size)
                } mutableCopy]];
            }
        }
    }

    // Newest first.
    [reports sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [b[@"date"] compare:a[@"date"]];
    }];
    // Only successfully identified reports count toward the limit, even for partial results.
    NSUInteger totalMatched = reports.count;
    BOOL truncated = totalMatched > (NSUInteger)limit;
    if (truncated) {
        [reports removeObjectsInRange:NSMakeRange(limit, reports.count - limit)];
    }

    // Keep the public epoch-seconds format after sorting at full precision.
    for (NSMutableDictionary *report in reports) {
        report[@"date"] = @([report[@"date"] longLongValue]);
    }

    LOG_LOG(@"crashlist count=%lu bundle=%@ scannedDirs=%lu",
            (unsigned long)reports.count, bundleId ?: @"-", (unsigned long)scanned.count);
    return @{@"reports": reports, @"count": @(reports.count), @"scanned_dirs": scanned,
             @"directory_status": directoryStatus, @"total_matched": @(totalMatched),
             @"truncated": @(truncated), @"partial": @(partial), @"file_errors": fileErrors};
}

- (NSDictionary *)crashLogContentAtPath:(NSString *)path error:(NSString **)error {
    if (error) *error = nil;
    if (path.length == 0) {
        if (error) *error = @"path is required";
        return nil;
    }
    // The listing already returned the actual path. Remapping could select a different report.
    NSError *readError = nil;
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&readError];
    if (!content) {
        if (error) *error = [NSString stringWithFormat:@"Cannot read crash log: %@",
                             readError.localizedDescription ?: @"unreadable"];
        return nil;
    }
    return @{@"path": path, @"content": content};
}

@end
