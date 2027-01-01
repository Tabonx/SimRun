// environment.h — the environment a sim process expects from launchd_sim (runtime, device, data container), plus where
// SkyRoom's own pieces live (inside SkyRoom.app, or next to a plain build in build/bin).
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class SRRuntime;

// SkyRoom.app, also in the server, whose own bundle is inside it (Contents/Helpers/SkyRoom.app).
NSBundle *SRAppBundle(void);
NSString *SRAppID(void);
// The settings, which the interface and the server share.
NSUserDefaults *SRDefaults(void);
// The user's, also when HOME is the simulated device's.
NSString *RealHome(void);


@interface SREnvironment : NSObject
// The simulated device's shared data directory (the daemons' HOME, SIMULATOR_SHARED_RESOURCES_DIRECTORY for apps):
// SKYROOM_DATA, else ~/Library/Developer/<SkyRoom or SkyRoomDev>/data. Holds what is managed centrally: the keychain, device-wide
// preferences, app group containers, daemon state.
+ (NSString *)dataDirectory;
// What of SkyRoom a system has no place for, as its processes tell it (sim/common/hook.h): a file for each system, named as it is.
+ (NSString *)misfitsDirectory;
+ (NSArray<NSString *> *)misfitsIn:(NSString *)system;
// What the runtimes' SpringBoards say about the devices' displays, for every SkyRoom on the Mac (docs/fidelity.md):
// SKYROOM_METRICS, else ~/Library/Caches/com.tabonx.skyroom/DeviceMetrics.
+ (NSString *)metricsDirectory;
// lsd's databases of the runtimes' apps, for every SkyRoom on the Mac (docs/springboard.md): SKYROOM_LAUNCH_SERVICES, else
// ~/Library/Caches/com.tabonx.skyroom/LaunchServices.
+ (NSString *)launchServicesDirectory;
// What Metal has compiled, for all apps on the Mac (docs/render.md), in a folder for each runtime's build: SKYROOM_SHADERS,
// else ~/Library/Caches/com.tabonx.skyroom/Shaders.
+ (NSString *)shadersDirectory;
+ (NSString *)shadersDirectoryForRuntime:(SRRuntime *)runtime;
// SkyRoom's sim-side pieces.
+ (NSString *)simboxPath;
+ (NSString *)simnsPath;                 // the simns helper
+ (NSString *)libraryDirectory;          // xpcservices.dylib, app.dylib + SimFramebuffer
+ (NSString *)injectedLibrariesWithExtra:(nullable NSString *)extra;   // SIMNS_INSERT value for apps, with this dylib
+ (NSString *)framebufferFramework;      // SIMULATOR_FRAMEBUFFER_FRAMEWORK value
// determinism.dylib, if `env` asks for a clock or a random seed of the app's own (docs/determinism.md); else nil
+ (nullable NSString *)determinismLibraryForEnvironment:(nullable NSArray<NSString *> *)env;
@end
NS_ASSUME_NONNULL_END
