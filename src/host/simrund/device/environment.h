// environment.h — the environment a sim process expects from launchd_sim (runtime, device, data container), plus where
// SimRun's own pieces live (inside SimRun.app, or next to a plain build in build/bin).
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@class SRRuntime;

// SimRun.app, also in the server, whose own bundle is inside it (Contents/Helpers/SimRun.app).
NSBundle *SRAppBundle(void);
NSString *SRAppID(void);
// The settings, which the interface and the server share.
NSUserDefaults *SRDefaults(void);
// The user's, also when HOME is the simulated device's.
NSString *RealHome(void);


@interface SREnvironment : NSObject
// The simulated device's shared data directory (the daemons' HOME, SIMULATOR_SHARED_RESOURCES_DIRECTORY for apps):
// SIMRUN_DATA, else ~/Library/Developer/<SimRun or SimRunDev>/data. Holds what is managed centrally: the keychain, device-wide
// preferences, app group containers, daemon state.
+ (NSString *)dataDirectory;
// What the runtimes' SpringBoards say about the devices' displays, for every SimRun on the Mac (docs/fidelity.md):
// SIMRUN_METRICS, else ~/Library/Caches/dev.simrun.SimRun/DeviceMetrics.
+ (NSString *)metricsDirectory;
// lsd's databases of the runtimes' apps, for every SimRun on the Mac (docs/springboard.md): SIMRUN_LAUNCH_SERVICES, else
// ~/Library/Caches/dev.simrun.SimRun/LaunchServices.
+ (NSString *)launchServicesDirectory;
// What Metal has compiled, for all apps on the Mac (docs/render.md), in a folder for each runtime's build: SIMRUN_SHADERS,
// else ~/Library/Caches/dev.simrun.SimRun/Shaders.
+ (NSString *)shadersDirectory;
+ (NSString *)shadersDirectoryForRuntime:(SRRuntime *)runtime;
// SimRun's sim-side pieces.
+ (NSString *)simboxPath;
+ (NSString *)simnsPath;                 // the simns helper
+ (NSString *)libraryDirectory;          // xpcservices.dylib, app.dylib + SimFramebuffer
+ (NSString *)injectedLibraries;         // SIMNS_INSERT value for apps (+ SIMAPP_EXTRA_INSERT)
+ (NSString *)injectedLibrariesWithExtra:(nullable NSString *)extra; // ... + this dylib instead
+ (NSString *)framebufferFramework;      // SIMULATOR_FRAMEBUFFER_FRAMEWORK value
// determinism.dylib, if `env` asks for a clock or a random seed of the app's own (docs/determinism.md); else nil
+ (nullable NSString *)determinismLibraryForEnvironment:(nullable NSArray<NSString *> *)env;
@end
NS_ASSUME_NONNULL_END
