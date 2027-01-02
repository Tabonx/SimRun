// runtime.h — the Simulator runtimes and device types on this Mac, and which of them an app runs on.
#pragma once
#import "environment.h"

NS_ASSUME_NONNULL_BEGIN
// A Simulator runtime: its RuntimeRoot and version.
@interface SRRuntime : NSObject
@property (readonly) NSString *root, *version, *build;   // ".../RuntimeRoot" (its real path), "27.1", "24A94401"
@property (readonly) NSString *name;                     // "iOS 27.1 (24A94401)"
+ (nullable instancetype)runtimeAtRoot:(nullable NSString *)root; // nil if it is not an iOS one
@end

// A simulated device model: a CoreSimulator device type (.simdevicetype). Its capabilities.plist is what libMobileGestalt
// answers from in every sim process (SIMULATOR_CAPABILITIES: Dynamic Island, corner radius, home button, artwork
// traits, ...); its screen is the display SkyRoom gives the app.
@interface SRDeviceType : NSObject
@property (readonly) NSString *identifier, *name, *family;   // "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", "iPhone 17 Pro", "iPhone" (or "iPad")
@property (readonly) NSString *bundlePath, *capabilitiesPath;
@property(readonly, nullable) NSString *modelIdentifier, *productClass;
@property(readonly) NSString *minRuntimeVersion; // "iPhone18,1", "V53", "26.0"
// The main screen in pixels (portrait): what apps draw, and what the display has.
@property (readonly) NSUInteger screenWidth, screenHeight, nativeWidth, nativeHeight;
@property (readonly) double screenScale, screenPitch, cornerRadius;
@property (readonly) NSUInteger innerWidth, innerHeight;   // the screen inside a phone that folds, whose main one is the cover; else 0
+ (nullable instancetype)deviceTypeAtPath:(NSString *)bundlePath; // nil if it isn't a device type SkyRoom can use
// SIMULATOR_CAPABILITIES, SIMULATOR_MODEL_IDENTIFIER, SIMULATOR_PRODUCT_CLASS, SIMULATOR_MAINSCREEN_* and the device
// type's own environment (profile.plist).
- (NSDictionary<NSString *, NSString *> *)variables;
@end

@interface SREnvironment (Runtimes)
// The installed iOS Simulator runtimes, newest first, as CoreSimulator lists them (`simctl list runtimes`; cached for
// 30 s, reloadInstalledRuntimes forgets that); the one with this build version, or nil.
+ (NSArray<SRRuntime *> *)installedRuntimes;
+ (void)reloadInstalledRuntimes;
// The iOS runtime used unless one is chosen: the newest installed, but one that only runs a special device (a build for
// the iPhone Duo alone) only if there is no other.
+ (nullable SRRuntime *)newestRuntime;
+ (nullable SRRuntime *)installedRuntimeWithBuild:(nullable NSString *)build;
// The runtime that `spec` names: a RuntimeRoot, or an installed runtime's build ("23A343"), name ("iOS 26.0 (23A343)")
// or version ("26.0"; the newest such build), or "iOS": the default runtime; nil if none.
+ (nullable SRRuntime *)runtimeMatching:(nullable NSString *)spec;
// The runtime chosen in the Settings (its build version; nil = the newest installed). Takes effect when
// SkyRoom starts or macOS has mounted or unmounted a runtime.
@property(class, copy, nullable) NSString *preferredRuntimeBuild;
// This process's runtime, which its shared simns and daemons run on and apps use unless they have their own:
// SKYROOM_RUNTIME_ROOT, else the preferred runtime, else the newest installed one; nil if none.
+ (nullable NSString *)runtimeRoot;
+ (nullable SRRuntime *)defaultRuntime; // runtimeRoot's
+ (nullable SRRuntime *)usualRuntime;   // the same without SKYROOM_RUNTIME_ROOT
// The device types `runtime` supports, as CoreSimulator lists them (newest first, iPhones before iPads); without simctl,
// the installed ones whose runtime version range includes it.
+ (NSArray<SRDeviceType *> *)deviceTypesForRuntime:(nullable SRRuntime *)runtime;
// The one of those with this identifier (or name), or nil.
+ (nullable SRDeviceType *)deviceTypeWithIdentifier:(nullable NSString *)identifier runtime:(nullable SRRuntime *)runtime;
// What an app runs as unless it is set to another one (Run With…): SKYROOM_DEVICE (identifier or name) if `runtime`
// supports it, else the newest supported iPhone with a 1206x2622 screen (a 6.3-inch Pro, preferably), else the newest
// supported iPhone, else the first supported device type; nil if there is none.
+ (nullable SRDeviceType *)defaultDeviceTypeForRuntime:(nullable SRRuntime *)runtime;
@end
NS_ASSUME_NONNULL_END
