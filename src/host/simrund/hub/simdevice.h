// simdevice.h — a booted simulator as CoreSimulator knows it: what it does, its screen, and shutting it down. Asking it
// directly takes 5 ms where a `simctl` takes 200, and doesn't hang while the simulator shuts down, as
// `simctl io screenshot` does for 45 s.
#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

NS_ASSUME_NONNULL_BEGIN
@interface SRSimDevice : NSObject
// `simulator`: { set, udid } (running.h). nil if CoreSimulator can't be reached or doesn't have it. This one and the
// methods may block for as long as CoreSimulator's service does: call them off the main thread.
+ (nullable instancetype)deviceOf:(NSDictionary *)simulator error:(NSString *_Nullable *_Nullable)error;
@property (readonly) BOOL booting, shuttingDown;
// Its screen, `height` pixels high; NULL if there is none, or if it is what the last call returned (`unchanged`).
- (nullable CGImageRef)newPictureOfHeight:(size_t)height unchanged:(BOOL *)unchanged CF_RETURNS_RETAINED;
- (nullable NSString *)shutDown; // returns once it is; what went wrong, or nil
@end
NS_ASSUME_NONNULL_END
