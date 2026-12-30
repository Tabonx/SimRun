#pragma once
#import "environment.h"

NS_ASSUME_NONNULL_BEGIN
@class SRDeviceType;

@interface SREnvironment (Variables)
// The variables that select a runtime (DYLD_ROOT_PATH, SIMULATOR_ROOT, SIMULATOR_RUNTIME_VERSION, ...).
+ (NSDictionary<NSString *, NSString *> *)runtimeVariablesForRoot:(NSString *)root;
// Variables a sim process needs (DYLD_ROOT_PATH, HOME = the simulated device's data dir, SIMULATOR_*, ...), for
// `root` or this process's runtime, simulating `deviceType` (nil: the runtime's default device type).
+ (NSDictionary<NSString *, NSString *> *)simulatorVariablesForRoot:(NSString *)root deviceType:(nullable SRDeviceType *)deviceType;
+ (NSDictionary<NSString *, NSString *> *)simulatorVariablesForRoot:(NSString *)root;
// `base` ("KEY=VALUE" strings, e.g. this process's environment) with `overrides` applied.
+ (NSArray<NSString *> *)environment:(NSArray<NSString *> *)base withOverrides:(NSDictionary<NSString *, NSString *> *)overrides;
+ (NSArray<NSString *> *)processEnvironment;
// SKYROOM_HOST_INTL value: the Mac's language & region preferences as JSON (null for a key the Mac doesn't set); nil if
// they can't be read.
+ (nullable NSString *)hostInternationalSettings;
@end
NS_ASSUME_NONNULL_END
