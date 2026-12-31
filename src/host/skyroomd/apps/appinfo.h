// appinfo.h — what an .app says of itself, and whether SkyRoom can run it.
#pragma once
#import <Cocoa/Cocoa.h>
#import "device/environment.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRAppInfo : NSObject
@property (readonly) NSString *path, *name, *bundleIdentifier, *executablePath;
@property (readonly) NSImage *icon;
@property (readonly) BOOL mac;          // a macOS app
@property (readonly) BOOL runsAsCopy;   // a device build, or unsealed: SkyRoom runs a copy it converts and signs (devicebuild.h); or a macOS app (maccopy.h)
// nil if `path` is an arm64 iOS Simulator app bundle, or a device build SkyRoom can convert; otherwise why
// it can't be launched.
+ (nullable NSString *)problemWithAppAtPath:(NSString *)path;
+ (nullable NSString *)problemWithMacAppAtPath:(NSString *)path;   // the same for a macOS app
+ (BOOL)isMacExecutable:(NSString *)path;
+ (instancetype)infoWithPath:(NSString *)path;
// The minimum OS version an executable's arm64 slice was built for ("26.0"), as dyld enforces it; nil if unknown.
+ (nullable NSString *)minimumOSVersionOfExecutable:(NSString *)path;
@end
NSString *SRMacVersion(void);   // "27.3.1"
NS_ASSUME_NONNULL_END
