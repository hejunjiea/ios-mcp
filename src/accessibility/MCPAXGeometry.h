#pragma once

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#include <limits.h>
#include <math.h>
#include <string.h>

static inline BOOL MCPAXCoordinateFitsInt(double value) {
    return isfinite(value) && value >= INT_MIN && value <= INT_MAX;
}

static inline BOOL MCPAXPointFitsInt(CGPoint point) {
    return MCPAXCoordinateFitsInt(point.x) && MCPAXCoordinateFitsInt(point.y);
}

static inline BOOL MCPAXRectFitsInt(CGRect rect) {
    return MCPAXPointFitsInt(rect.origin) &&
           MCPAXCoordinateFitsInt(rect.size.width) && MCPAXCoordinateFitsInt(rect.size.height) &&
           MCPAXCoordinateFitsInt(CGRectGetMinX(rect)) && MCPAXCoordinateFitsInt(CGRectGetMinY(rect));
}

static inline BOOL MCPAXReadCoordinate(id object, double *value) {
    if ([object isKindOfClass:[NSNumber class]]) {
        *value = [object doubleValue];
    } else if ([object isKindOfClass:[NSString class]]) {
        NSScanner *scanner = [NSScanner scannerWithString:object];
        if (![scanner scanDouble:value] || !scanner.isAtEnd) return NO;
    } else {
        return NO;
    }
    return MCPAXCoordinateFitsInt(*value);
}

static inline BOOL MCPAXReadPair(NSScanner *scanner, double *first, double *second) {
    return [scanner scanString:@"{" intoString:NULL] &&
           [scanner scanDouble:first] && [scanner scanString:@"," intoString:NULL] &&
           [scanner scanDouble:second] && [scanner scanString:@"}" intoString:NULL];
}

static inline BOOL MCPAXReadValue(id object, const char *type, void *value, NSUInteger size) {
    if (![object isKindOfClass:[NSValue class]] || strcmp([object objCType], type) != 0) return NO;
    [(NSValue *)object getValue:value size:size];
    return YES;
}

// Plain Foundation representations. The AX provider can additionally decode native AXValue objects.
static inline BOOL MCPAXReadRect(id object, CGRect *rect) {
    CGRect parsed;
    if (MCPAXReadValue(object, @encode(CGRect), &parsed, sizeof(parsed))) {
        if (!MCPAXRectFitsInt(parsed)) return NO;
        *rect = parsed;
        return YES;
    }

    double x, y, width, height;
    if ([object isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = object;
        if (!MCPAXReadCoordinate(dict[@"x"] ?: dict[@"X"], &x) ||
            !MCPAXReadCoordinate(dict[@"y"] ?: dict[@"Y"], &y) ||
            !MCPAXReadCoordinate(dict[@"width"] ?: dict[@"Width"], &width) ||
            !MCPAXReadCoordinate(dict[@"height"] ?: dict[@"Height"], &height)) return NO;
    } else if ([object isKindOfClass:[NSArray class]]) {
        NSArray *values = object;
        if (values.count < 4 || !MCPAXReadCoordinate(values[0], &x) || !MCPAXReadCoordinate(values[1], &y) ||
            !MCPAXReadCoordinate(values[2], &width) || !MCPAXReadCoordinate(values[3], &height)) return NO;
    } else if ([object isKindOfClass:[NSString class]]) {
        NSScanner *scanner = [NSScanner scannerWithString:object];
        if (![scanner scanString:@"{" intoString:NULL] || !MCPAXReadPair(scanner, &x, &y) ||
            ![scanner scanString:@"," intoString:NULL] || !MCPAXReadPair(scanner, &width, &height) ||
            ![scanner scanString:@"}" intoString:NULL] || !scanner.isAtEnd) return NO;
    } else {
        return NO;
    }
    parsed = CGRectMake(x, y, width, height);
    if (!MCPAXRectFitsInt(parsed)) return NO;
    *rect = parsed;
    return YES;
}

static inline BOOL MCPAXReadPoint(id object, CGPoint *point) {
    CGPoint parsed;
    if (MCPAXReadValue(object, @encode(CGPoint), &parsed, sizeof(parsed))) {
        if (!MCPAXPointFitsInt(parsed)) return NO;
        *point = parsed;
        return YES;
    }

    double x, y;
    if ([object isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = object;
        if (!MCPAXReadCoordinate(dict[@"x"] ?: dict[@"X"], &x) ||
            !MCPAXReadCoordinate(dict[@"y"] ?: dict[@"Y"], &y)) return NO;
    } else if ([object isKindOfClass:[NSArray class]]) {
        NSArray *values = object;
        if (values.count < 2 || !MCPAXReadCoordinate(values[0], &x) || !MCPAXReadCoordinate(values[1], &y)) return NO;
    } else if ([object isKindOfClass:[NSString class]]) {
        NSScanner *scanner = [NSScanner scannerWithString:object];
        if (!MCPAXReadPair(scanner, &x, &y) || !scanner.isAtEnd) return NO;
    } else {
        return NO;
    }
    parsed = CGPointMake(x, y);
    if (!MCPAXPointFitsInt(parsed)) return NO;
    *point = parsed;
    return YES;
}
