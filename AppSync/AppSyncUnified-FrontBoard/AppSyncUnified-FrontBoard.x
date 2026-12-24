#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

// 诊断日志策略：
// - 默认关闭，设备上存在 /tmp/ios-mcp-appsync-frontboard.enable 时才写入；
// - 开关只在 dylib 加载时判定一次，改动开关后需重启对应进程才生效；
// - fd 只打开一次并常驻，hook 命中后的写入路径只剩 write()，
//   不再每次调用都做 mkdir/stat/open/lseek/close；
// - 文件超过 1 MiB 自动截断，避免无限增长占满数据分区。
static NSString *const kMCPASUFBLogPath = @"/tmp/ios-mcp-appsync-frontboard.log";
static NSString *const kMCPASUFBLogEnablePath = @"/tmp/ios-mcp-appsync-frontboard.enable";
static const size_t kMCPASUFBLogMaxBytes = 1024 * 1024;

static int gMCPASUFBLogFD = -1;
static volatile BOOL gMCPASUFBLogEnabled = NO;
static volatile size_t gMCPASUFBLogSize = 0;
static dispatch_once_t gMCPASUFBLogToken;

static void MCPAppSyncFrontBoardLogInit(void) {
	dispatch_once(&gMCPASUFBLogToken, ^{
		const char *enablePath = kMCPASUFBLogEnablePath.UTF8String;
		if (enablePath == NULL || access(enablePath, F_OK) != 0) {
			return;
		}

		int fd = open(kMCPASUFBLogPath.UTF8String, O_WRONLY | O_CREAT | O_APPEND, 0644);
		if (fd < 0) {
			return;
		}

		off_t size = lseek(fd, 0, SEEK_END);
		if (size < 0) {
			close(fd);
			return;
		}
		if ((size_t)size >= kMCPASUFBLogMaxBytes) {
			if (ftruncate(fd, 0) != 0) {
				close(fd);
				return;
			}
			size = 0;
		}

		gMCPASUFBLogSize = (size_t)size;
		gMCPASUFBLogFD = fd;
		gMCPASUFBLogEnabled = YES;
	});
}

static void MCPAppSyncFrontBoardLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

static void MCPAppSyncFrontBoardLog(NSString *format, ...) {
	if (!gMCPASUFBLogEnabled || gMCPASUFBLogFD < 0 || format == nil) {
		return;
	}

	va_list args;
	va_start(args, format);
	NSString *line = [[NSString alloc] initWithFormat:format arguments:args];
	va_end(args);
	if (line.length == 0) {
		return;
	}

	NSMutableData *data = [[line dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
	if (data.length == 0) {
		return;
	}
	[data appendBytes:"\n" length:1];

	if (gMCPASUFBLogSize + data.length > kMCPASUFBLogMaxBytes) {
		if (ftruncate(gMCPASUFBLogFD, 0) != 0) {
			return;
		}
		gMCPASUFBLogSize = 0;
	}

	const uint8_t *bytes = (const uint8_t *)data.bytes;
	size_t remaining = data.length;
	while (remaining > 0) {
		ssize_t written = write(gMCPASUFBLogFD, bytes, remaining);
		if (written <= 0) {
			if (written < 0 && errno == EINTR) {
				continue;
			}
			return;
		}
		bytes += written;
		remaining -= (size_t)written;
	}
	__sync_fetch_and_add(&gMCPASUFBLogSize, data.length);
}

#ifdef DEBUG
	#define LOG(LogContents, ...) NSLog((@"[AppSync Unified] [dylib-FrontBoard] [%s] [L%d] " LogContents), __FUNCTION__, __LINE__, ##__VA_ARGS__)
#else
	#define LOG(...)
#endif

// Located in iOS 14.x and above's FrontBoardServices.framework
%hook FBSSignatureValidationService
-(NSUInteger) trustStateForApplication:(id)application {
	LOG(@"Original response for FBSSignatureValidationService trustStateForApplication: application == %@, retval == %lu", application, (unsigned long)%orig(application));
	MCPAppSyncFrontBoardLog(@"FBSSignatureValidationService trustStateForApplication:%@", application);
	// Returns 8 for a trusted, valid app.
	// Returns 4 when showing the 「"アプリ"はもう利用できません」 message.
	return 8;
}
%end

// Located in iOS 9.3.x 〜 iOS 13.x's FrontBoard.framework
%hook FBApplicationTrustData
-(NSUInteger) trustStateWithTrustRequiredReasons:(NSUInteger *)reasons {
	LOG(@"Original response for FBApplicationTrustData trustStateWithTrustRequiredReasons: reasons == %lu, retval == %lu", (unsigned long)reasons, (unsigned long)%orig(reasons));
	MCPAppSyncFrontBoardLog(@"FBApplicationTrustData trustStateWithTrustRequiredReasons");
	// 受信任时没有任何"需要信任的原因"，必须写回 out 参数，
	// 否则调用方会读到未初始化的栈值并据此判断。
	if (reasons != NULL) {
		*reasons = 0;
	}
	// Returns 2 for a trusted, valid app.
	return 2;
}

-(NSUInteger) trustState {
	LOG(@"Original response for FBApplicationTrustData trustState: retval == %lu", (unsigned long)%orig());
	MCPAppSyncFrontBoardLog(@"FBApplicationTrustData trustState");
	return 2;
}
%end

%ctor {
	MCPAppSyncFrontBoardLogInit();
	LOG(@"kCFCoreFoundationVersionNumber = %f", kCFCoreFoundationVersionNumber);
	MCPAppSyncFrontBoardLog(@"ctor loaded, CF=%f", kCFCoreFoundationVersionNumber);
}
