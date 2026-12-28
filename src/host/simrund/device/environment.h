// environment.h — the environment a sim process expects from launchd_sim (runtime, device, data container), plus where
// SimRun's own pieces live (inside SimRun.app, or next to a plain build in build/bin).
#pragma once
#import <Foundation/Foundation.h>

// SimRun.app, also in the server, whose own bundle is inside it (Contents/Helpers/SimRun.app).
NSBundle *SRAppBundle(void);
NSString *SRAppID(void);
// The settings, which the interface and the server share.
NSUserDefaults *SRDefaults(void);

// A Simulator runtime: its RuntimeRoot and version.
@interface SRRuntime : NSObject
@property (readonly) NSString *root, *version, *build;   // ".../RuntimeRoot" (its real path), "27.1", "24A94401"
@property (readonly) NSString *name;                     // "iOS 27.1 (24A94401)"
+ (instancetype)runtimeAtRoot:(NSString *)root;          // nil if it is not an iOS one
@end

// A simulated device model: a CoreSimulator device type (.simdevicetype). Its capabilities.plist is what libMobileGestalt
// answers from in every sim process (SIMULATOR_CAPABILITIES: Dynamic Island, corner radius, home button, artwork
// traits, ...); its screen is the display SimRun gives the app.
@interface SRDeviceType : NSObject
@property (readonly) NSString *identifier, *name, *family;   // "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", "iPhone 17 Pro", "iPhone" (or "iPad")
@property (readonly) NSString *bundlePath, *capabilitiesPath;
@property (readonly) NSString *modelIdentifier, *productClass, *minRuntimeVersion;   // "iPhone18,1", "V53", "26.0"
// The main screen in pixels (portrait): what apps draw, and what the display has.
@property (readonly) NSUInteger screenWidth, screenHeight, nativeWidth, nativeHeight;
@property (readonly) double screenScale, screenPitch, cornerRadius;
+ (instancetype)deviceTypeAtPath:(NSString *)bundlePath;   // nil if it isn't a device type SimRun can use
// SIMULATOR_CAPABILITIES, SIMULATOR_MODEL_IDENTIFIER, SIMULATOR_PRODUCT_CLASS, SIMULATOR_MAINSCREEN_* and the device
// type's own environment (profile.plist).
- (NSDictionary<NSString *, NSString *> *)variables;
@end

@interface SREnvironment : NSObject
// The installed iOS Simulator runtimes, newest first, as CoreSimulator lists them (`simctl list runtimes`; cached for
// 30 s, reloadInstalledRuntimes forgets that); the one with this build version, or nil.
+ (NSArray<SRRuntime *> *)installedRuntimes;
+ (void)reloadInstalledRuntimes;
// The iOS runtime used unless one is chosen: the newest installed, but one that only runs a special device (a build for
// the iPhone Duo alone) only if there is no other.
+ (SRRuntime *)newestRuntime;
+ (SRRuntime *)installedRuntimeWithBuild:(NSString *)build;
// The runtime that `spec` names: a RuntimeRoot, or an installed runtime's build ("23A343"), name ("iOS 26.0 (23A343)")
// or version ("26.0"; the newest such build), or "iOS": the default runtime; nil if none.
+ (SRRuntime *)runtimeMatching:(NSString *)spec;
// The runtime chosen in the Settings (its build version; nil = the newest installed). Takes effect the next
// time SimRun starts: runtimeRoot is read once.
@property (class, copy) NSString *preferredRuntimeBuild;
// This process's runtime, which its shared simns and daemons run on and apps use unless they have their own:
// SIMRUN_RUNTIME_ROOT, else the preferred runtime, else the newest installed one; nil if none.
+ (NSString *)runtimeRoot;
+ (SRRuntime *)defaultRuntime;   // runtimeRoot's
// The variables that select a runtime (DYLD_ROOT_PATH, SIMULATOR_ROOT, SIMULATOR_RUNTIME_VERSION, ...).
+ (NSDictionary<NSString *, NSString *> *)runtimeVariablesForRoot:(NSString *)root;
// The device types `runtime` supports, as CoreSimulator lists them (newest first, iPhones before iPads); without simctl,
// the installed ones whose runtime version range includes it.
+ (NSArray<SRDeviceType *> *)deviceTypesForRuntime:(SRRuntime *)runtime;
// The one of those with this identifier (or name), or nil.
+ (SRDeviceType *)deviceTypeWithIdentifier:(NSString *)identifier runtime:(SRRuntime *)runtime;
// What an app runs as unless it is set to another one (Run With…): SIMRUN_DEVICE (identifier or name) if `runtime`
// supports it, else the newest supported iPhone with a 1206x2622 screen (a 6.3-inch Pro, preferably), else the newest
// supported iPhone, else the first supported device type; nil if there is none.
+ (SRDeviceType *)defaultDeviceTypeForRuntime:(SRRuntime *)runtime;
// Variables a sim process needs (DYLD_ROOT_PATH, HOME = the simulated device's data dir, SIMULATOR_*, ...), for
// `root` or this process's runtime, simulating `deviceType` (nil: the runtime's default device type).
+ (NSDictionary<NSString *, NSString *> *)simulatorVariablesForRoot:(NSString *)root deviceType:(SRDeviceType *)deviceType;
+ (NSDictionary<NSString *, NSString *> *)simulatorVariablesForRoot:(NSString *)root;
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
// Each app's own data container — its HOME, like an iOS sandbox container: <data>/Containers/Data/Application/<id>,
// <id> being the app's bundle identifier (the executable's name for a bare binary). An app can also run in other
// profiles, each its own container of that app (<data>/Containers/Data/Profiles/<id>/<profile>), so it can run several
// times at once with separate data; profile nil is the default container. normalizedProfile: nil for nil, "" and
// "default", else the name; problemWithProfileName: why it can't be a profile name (it names a directory), or nil.
+ (NSString *)normalizedProfile:(NSString *)name;
+ (NSString *)problemWithProfileName:(NSString *)name;
+ (NSString *)profile:(NSString *)name of:(NSString *)identifier;   // normalized, and spelled as on disk if it is there
+ (BOOL)profile:(NSString *)a isProfile:(NSString *)b;   // as the disk has it: whatever the case of its letters
+ (NSString *)containerIdentifierForExecutable:(NSString *)executable;
+ (NSString *)containerPathForIdentifier:(NSString *)identifier profile:(NSString *)profile;
// Where an app in a profile has its app groups and keychain, laid out as in dataDirectory: there for the
// default profile, in the container for another. src/sim/common/groups.c knows it too.
+ (NSString *)sharedDirectoryForIdentifier:(NSString *)identifier profile:(NSString *)profile;
+ (NSString *)createContainerForIdentifier:(NSString *)identifier profile:(NSString *)profile;   // the path, with Documents/, Library/, tmp/ made
// The apps that have a data container (identifiers, sorted), and an app's profiles: "default" (if it has its default
// container) first, then the others by name.
+ (NSArray<NSString *> *)containerIdentifiers;
+ (NSArray<NSString *> *)profilesForIdentifier:(NSString *)identifier;
// `base` ("KEY=VALUE" strings, e.g. this process's environment) with `overrides` applied.
+ (NSArray<NSString *> *)environment:(NSArray<NSString *> *)base withOverrides:(NSDictionary<NSString *, NSString *> *)overrides;
+ (NSArray<NSString *> *)processEnvironment;
// SIMRUN_HOST_INTL value: the Mac's language & region preferences as JSON (null for a key the Mac doesn't set); nil if
// they can't be read.
+ (NSString *)hostInternationalSettings;

// SimRun's sim-side pieces.
+ (NSString *)simboxPath;
+ (NSString *)simnsPath;                 // the simns helper
+ (NSString *)libraryDirectory;          // xpcservices.dylib, app.dylib + SimFramebuffer
+ (NSString *)injectedLibraries;         // SIMNS_INSERT value for apps (+ SIMAPP_EXTRA_INSERT)
+ (NSString *)injectedLibrariesWithExtra:(NSString *)extra;   // ... + this dylib instead
+ (NSString *)framebufferFramework;      // SIMULATOR_FRAMEBUFFER_FRAMEWORK value
// determinism.dylib, if `env` asks for a clock or a random seed of the app's own (docs/determinism.md); else nil
+ (NSString *)determinismLibraryForEnvironment:(NSArray<NSString *> *)env;
@end
