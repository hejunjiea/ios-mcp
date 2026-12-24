#import "../src/common/IOSMCPPreferences.h"
#include <assert.h>
#include <math.h>

int main(void) {
    @autoreleasepool {
        for (id value in @[@1024, @65535, @8099.0, @" 8099\n", @"65535",
                           [NSDecimalNumber decimalNumberWithString:@"8099"]]) {
            uint16_t port = 0;
            assert(IOSMCPParsePortValue(value, &port));
            assert(port == [value integerValue]);
            assert(IOSMCPParsePortValue(value, NULL));
        }

        for (id value in @[@8099.5, @65535.5, @"8099.5", @1023, @65536, @YES,
                           @(NAN), @(INFINITY), @(-INFINITY), @"8099x", @"", NSNull.null,
                           [NSDecimalNumber decimalNumberWithString:@"8099.00000000000000001"]]) {
            uint16_t port = 8090;
            assert(!IOSMCPParsePortValue(value, &port));
            assert(port == 8090);
        }
        puts("PASS configured port integer, bounds, invalid input, and unchanged output on failure");
    }
}
