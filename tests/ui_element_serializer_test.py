#!/usr/bin/env python3
"""Run the production AX serializer on macOS with UIKit geometry/trait shims."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

FIXTURE = r'''
#import "MCPUIElementSerializer.h"
#import "MCPAXQueryContext.h"
#import "MCPAXGeometry.h"
#include <assert.h>
#include <math.h>

int main(void) {
    @autoreleasepool {
        MCPUIElementSerializer *serializer = [MCPUIElementSerializer new];
        MCPAXQueryContext *context = [MCPAXQueryContext new];
        NSDictionary *(^normalize)(NSDictionary *) = ^NSDictionary *(NSDictionary *raw) {
            return [serializer normalizedElementFromRawElement:raw context:context point:CGPointZero];
        };
        NSDictionary *valid = @{@"x": @12.5, @"y": @-3, @"width": @50, @"height": @17};
        assert([normalize(@{@"frame": valid})[@"frame"] isEqual:valid]);
        NSDictionary *alias = @{@"X": @"12.5", @"Y": @-3, @"Width": @50, @"Height": @17};
        assert([normalize(@{@"frame": alias})[@"frame"] isEqual:valid]);
        assert([normalize(@{@"frame": @[@12, @-3, @50, @17]})[@"frame"][@"x"] isEqual:@12]);
        NSDictionary *zero = @{@"x": @0, @"y": @0, @"width": @0, @"height": @0};
        assert([normalize(@{@"frame": @"{{0, 0}, {0, 0}}"})[@"frame"] isEqual:zero]);
        CGRect native = CGRectMake(12, -3, 50, 17);
        NSValue *value = [NSValue valueWithBytes:&native objCType:@encode(CGRect)];
        assert([normalize(@{@"frame": value})[@"frame"][@"x"] isEqual:@12]);
        CGPoint point;
        assert(MCPAXReadPoint(@{@"X": @"2.5", @"Y": @-4}, &point));
        assert(CGPointEqualToPoint(point, CGPointMake(2.5, -4)));
        assert(MCPAXReadPoint(@"{0, 0}", &point) && CGPointEqualToPoint(point, CGPointZero));
        assert(!MCPAXReadPoint(@[@1, NSNull.null], &point));
        assert(!MCPAXReadPoint(@[@1e100, @0], &point));
        assert(!MCPAXReadPoint(@"invalid0", &point));
        NSDictionary *invalidQuery = [serializer normalizedElementFromRawElement:@{} context:context
                                                                             point:CGPointMake(INFINITY, 0)];
        assert(!invalidQuery[@"queryPoint"]);
        NSArray *invalid = @[NSNull.null, @[@1, NSNull.null, @4, @5], @[@1, @2, @(INFINITY), @4],
                             @[@1e100, @2, @4, @5], @"invalid0",
                             @{@"x": @1e100, @"y": @1, @"width": @2, @"height": @4},
                             @{@"x": NSNull.null, @"y": @1, @"width": @2, @"height": @4},
                             @{@"x": @"15px", @"y": @1, @"width": @2, @"height": @4}];
        for (id frame in invalid) {
            NSDictionary *result = normalize(@{@"frame": frame, @"visibleFrame": frame, @"label": @"still present"});
            assert(!result[@"frame"] && !result[@"visibleFrame"]);
            assert([result[@"label"] isEqual:@"still present"]);
            assert([NSJSONSerialization isValidJSONObject:result]);
            assert([normalize(@{@"frame": valid, @"visibleFrame": frame})[@"visibleFrame"] isEqual:valid]);
        }
        NSDictionary *hidden = normalize(@{@"frame": valid, @"hidden": @YES});
        assert([hidden[@"visible"] isEqual:@NO] && [hidden[@"hittable"] isEqual:@NO]);
        NSDictionary *explicit = normalize(@{@"frame": valid, @"hidden": @YES, @"visible": @YES});
        assert([explicit[@"visible"] isEqual:@YES] && [explicit[@"hittable"] isEqual:@YES]);
        NSDictionary *unknown = normalize(@{@"visible": NSNull.null, @"hittable": NSNull.null, @"enabled": @NO});
        assert([unknown[@"visible"] isEqual:@YES] && [unknown[@"hittable"] isEqual:@NO]);
        for (NSString *validTraits in @[@"1", @" 0x1 ", @"0X1", @"18446744073709551615"]) {
            NSDictionary *node = normalize(@{@"traits": validTraits, @"label": @"取消"});
            assert([node[@"trait_names"] containsObject:@"button"]);
        }
        for (NSString *invalidTraits in @[@"1pt", @"0x1?", @"-1", @"18446744073709551616"]) {
            NSDictionary *node = normalize(@{@"traits": invalidTraits, @"label": @"取消"});
            assert(!node[@"trait_names"]);
            assert([node[@"label"] isEqual:@"取消"]);
        }
        for (NSNumber *bad in @[@-1, @1.75, @(NAN), @(INFINITY), @(0x1p64)]) {
            NSDictionary *node = normalize(@{@"traits": bad});
            assert(!node[@"trait_names"]);
        }
        for (NSNumber *good in @[@1.0, @1ULL, @18446744073709551615ULL]) {
            NSDictionary *node = normalize(@{@"traits": good});
            assert([node[@"trait_names"] containsObject:@"button"]);
        }
        assert(![normalize(@{@"child_count": @-1})[@"elementType"] isEqual:@"group"]);
        assert([normalize(@{@"child_count": @18446744073709551615ULL})[@"elementType"] isEqual:@"group"]);
        context.contextId = 77;
        context.displayId = 88;
        NSDictionary *ids = normalize(@{
            @"contextId": @"0x2A", @"displayId": @4294967297ULL, @"window_display_id": @"51",
            @"children": @[@{@"contextId": @-1, @"displayId": @1.5}, @{@"window_context_id": @"4294967295"}]
        });
        assert([ids[@"contextId"] isEqual:@42]);
        assert([ids[@"displayId"] isEqual:@51]);
        assert([ids[@"children"][0][@"contextId"] isEqual:@42]);
        assert([ids[@"children"][0][@"displayId"] isEqual:@51]);
        assert([ids[@"children"][1][@"contextId"] isEqual:@4294967295ULL]);
        NSDictionary *fallbackIDs = normalize(@{@"contextId": @"42x", @"displayId": @-1});
        assert([fallbackIDs[@"contextId"] isEqual:@77] && [fallbackIDs[@"displayId"] isEqual:@88]);
        context.contextId = 0;
        context.displayId = 0;
        NSDictionary *invalidIDs = normalize(@{@"contextId": @4294967297ULL, @"displayId": @"1.5"});
        assert(!invalidIDs[@"contextId"] && !invalidIDs[@"displayId"]);
        NSDictionary *partial = normalize(@{@"traits": @(NAN), @"label": @"still present",
            @"children": @[@{@"child_count": @(INFINITY), @"label": @"child remains"}]});
        assert([NSJSONSerialization isValidJSONObject:partial]);
        assert(!partial[@"traits"] && !partial[@"children"][0][@"child_count"]);
        assert([partial[@"label"] isEqual:@"still present"]);
        assert([partial[@"children"][0][@"label"] isEqual:@"child remains"]);
        assert([normalize(@{@"traits": @"0x1", @"child_count": @2})[@"traits"] isEqual:@"0x1"]);
        context.pid = 42;
        context.bundleId = @"com.example.frontmost";
        context.processName = @"Frontmost";
        NSDictionary *missingHost = normalize(@{@"pid": NSNull.null, @"bundleId": @"", @"processName": NSNull.null});
        assert([missingHost[@"pid"] isEqual:@42]);
        assert([missingHost[@"bundleId"] isEqual:context.bundleId]);
        assert([missingHost[@"processName"] isEqual:context.processName]);
        NSDictionary *remoteNode = normalize(@{@"pid": @"13"});
        assert([remoteNode[@"pid"] isEqual:@13]);
        assert([remoteNode[@"id"] hasPrefix:@"pid:13|"]);
        assert(!remoteNode[@"bundleId"] && !remoteNode[@"processName"]);
        assert([normalize(@{@"pid": @4294967297ULL})[@"pid"] isEqual:@42]);
        assert([normalize(@{@"pid": @13, @"bundleId": @"com.example.remote"})[@"bundleId"] isEqual:@"com.example.remote"]);
        context.contextId = 77;
        context.displayId = 88;
        context.sceneIdentifier = @"frontmost-scene";
        NSDictionary *foreignTree = normalize(@{@"pid": @13, @"contextId": @123, @"children": @[
            @{@"label": @"same remote process"}, @{@"pid": @55}, @{@"pid": @42}
        ]});
        assert([foreignTree[@"contextId"] isEqual:@123] && !foreignTree[@"displayId"]);
        assert(!foreignTree[@"semanticContext"][@"sceneIdentifier"]);
        NSDictionary *remoteChild = foreignTree[@"children"][0];
        assert([remoteChild[@"pid"] isEqual:@13] && [remoteChild[@"contextId"] isEqual:@123]);
        assert(!remoteChild[@"displayId"] && !remoteChild[@"bundleId"]);
        NSDictionary *otherChild = foreignTree[@"children"][1];
        assert([otherChild[@"pid"] isEqual:@55] && !otherChild[@"contextId"] && !otherChild[@"displayId"]);
        NSDictionary *queryChild = foreignTree[@"children"][2];
        assert([queryChild[@"contextId"] isEqual:@77] && [queryChild[@"displayId"] isEqual:@88]);
        assert([queryChild[@"semanticContext"][@"sceneIdentifier"] isEqual:context.sceneIdentifier]);
        NSDictionary *badSemantic = normalize(@{@"pid": @13, @"semanticContext": @{
            @"contextId": @(NAN), @"displayId": @(INFINITY), @"sceneIdentifier": NSNull.null,
            @"label": @"keep diagnostic metadata"
        }});
        assert([NSJSONSerialization isValidJSONObject:badSemantic]);
        assert(!badSemantic[@"semanticContext"][@"contextId"] && !badSemantic[@"semanticContext"][@"displayId"]);
        assert(!badSemantic[@"semanticContext"][@"sceneIdentifier"]);
        assert([badSemantic[@"semanticContext"][@"label"] isEqual:@"keep diagnostic metadata"]);
        NSDictionary *semanticFallback = normalize(@{@"semanticContext": @{@"sceneIdentifier": NSNull.null}});
        assert([semanticFallback[@"semanticContext"][@"sceneIdentifier"] isEqual:context.sceneIdentifier]);
        puts("PASS AX serializer geometry, process-scoped inheritance and semantic metadata");
    }
}
'''


def main():
    traits = (
        "Button Link Image SearchField KeyboardKey StaticText Header TabBar Adjustable "
        "Selected NotEnabled SummaryElement AllowsDirectInteraction"
    ).split()
    shim = """#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
typedef uint64_t UIAccessibilityTraits;
#define UIAccessibilityTraitNone 0
"""
    shim += "\n".join(f"#define UIAccessibilityTrait{name} (1ULL << {i})" for i, name in enumerate(traits))
    with tempfile.TemporaryDirectory(prefix="ios-mcp-ax-serializer-") as work:
        base = Path(work)
        (base / "UIKit").mkdir()
        (base / "UIKit" / "UIKit.h").write_text(shim)
        source = base / "fixture.m"
        source.write_text(FIXTURE)
        runner = base / "fixture"
        subprocess.run(
            ["xcrun", "clang", "-fobjc-arc", "-fblocks", "-I", work, "-I", str(ROOT / "src/accessibility"),
             "-framework", "Foundation", "-framework", "CoreGraphics",
             str(ROOT / "src/accessibility/MCPUIElementSerializer.m"), str(ROOT / "src/accessibility/MCPAXQueryContext.m"),
             str(source), "-o", str(runner)], check=True,
        )
        subprocess.run([str(runner)], check=True, cwd=work)


if __name__ == "__main__":
    main()
