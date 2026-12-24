#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN

/// Handle for an in-flight accessibility query. Cancelling guarantees the
/// completion block is invoked exactly once (with a cancellation error), and
/// prevents any queued retry from doing more AX work.
@interface MCPAXQueryHandle : NSObject

- (void)cancel;
- (void)cancelWithReason:(NSString *)reason;

@end

@interface AccessibilityManager : NSObject

+ (instancetype)sharedInstance;

/// Drop any cached compact UI snapshot. Call after actions that may change
/// on-screen content (taps, swipes, text input, app launch/kill, ...).
- (void)invalidateCompactUISnapshotCache;

/// Get frontmost application info resolved from SpringBoard/runtime state.
/// Returns keys like pid, bundleId, name when available.
- (NSDictionary *)frontmostApplicationInfo;

- (void)getCompactUIElementsWithMaxElements:(NSInteger)maxElements
                                visibleOnly:(BOOL)visibleOnly
                              clickableOnly:(BOOL)clickableOnly
                                 completion:(void (^ _Nullable)(NSDictionary * _Nullable payload, NSString * _Nullable error))completion;

/// Same as above with a wall-clock timeout. Retries are scheduled
/// asynchronously, so a slow or failing query never blocks the AX queue.
- (MCPAXQueryHandle *)getCompactUIElementsWithMaxElements:(NSInteger)maxElements
                                              visibleOnly:(BOOL)visibleOnly
                                            clickableOnly:(BOOL)clickableOnly
                                                  timeout:(NSTimeInterval)timeout
                                               completion:(void (^ _Nullable)(NSDictionary * _Nullable payload, NSString * _Nullable error))completion;

/// Get the accessibility element at a specific screen point
- (void)getElementAtPoint:(CGPoint)point
               completion:(void (^ _Nullable)(NSDictionary * _Nullable element, NSString * _Nullable error))completion;

- (MCPAXQueryHandle *)getElementAtPoint:(CGPoint)point
                                timeout:(NSTimeInterval)timeout
                             completion:(void (^ _Nullable)(NSDictionary * _Nullable element, NSString * _Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
