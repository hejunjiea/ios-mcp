#import "../src/accessibility/MCPUIElementsFacade.h"
#import "../src/accessibility/MCPAXRemoteContextResolver.h"
#import "../src/accessibility/MCPAXQueryContext.h"
#import "../src/accessibility/MCPUIElementSerializer.h"
#include <assert.h>

@implementation MCPAXRemoteContextResolver
- (MCPAXQueryContext *)frontmostContext {
    MCPAXQueryContext *context = [MCPAXQueryContext new];
    context.pid = 42;
    return context;
}
@end

@implementation MCPUIElementSerializer
- (NSDictionary *)normalizedElementFromRawElement:(NSDictionary *)rawElement
                                          context:(MCPAXQueryContext *)context
                                            point:(CGPoint)point {
    return [rawElement isKindOfClass:NSDictionary.class] ? rawElement : nil;
}
@end

int main(void) {
    @autoreleasepool {
        MCPAXRemoteContextResolver *resolver = [MCPAXRemoteContextResolver new];
        MCPUIElementSerializer *serializer = [MCPUIElementSerializer new];
        __block id providerResult = NSNull.null;
        __block NSString *providerError = nil;
        MCPUIElementsFacade *facade = [[MCPUIElementsFacade alloc]
            initWithContextResolver:resolver serializer:serializer
            directElementProvider:^NSDictionary *(MCPAXQueryContext *context, CGPoint p, NSString **error) {
                *error = providerError;
                return providerResult;
            }];

        NSString *error = nil;
        assert(![facade elementAtPoint:CGPointZero error:&error]);
        assert([error containsString:@"providers=direct_ax"]);
        assert([error containsString:@"invalid UI element"]);

        providerResult = nil;
        providerError = @"AX result unavailable";
        assert(![facade elementAtPoint:CGPointZero error:&error]);
        assert([error containsString:providerError]);

        providerResult = @{@"label": @"取消"};
        providerError = nil;
        NSDictionary *result = [facade elementAtPoint:CGPointZero error:&error];
        assert([result[@"label"] isEqual:@"取消"] && !error);
        assert([result[@"providerUsed"] isEqual:@"direct_ax"]);
        assert([result[@"providerDiagnostics"][@"attemptedProviders"] isEqual:@[@"direct_ax"]]);
        puts("PASS AX facade malformed provider diagnostics and successful retry");
    }
}
