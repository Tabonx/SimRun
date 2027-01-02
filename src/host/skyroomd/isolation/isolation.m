// isolation.m — see isolation.h.
#import "isolation.h"
#import "closed/closed.h"
#import "device/environment.h"
#import <AppKit/AppKit.h>
#include <stdlib.h>

extern char *sandbox_extension_issue_file(const char *extension, const char *path, uint32_t flags);
extern char *sandbox_extension_issue_generic(const char *extension, uint32_t flags);
static const char kExtension[] = "com.apple.app-sandbox.read-write", kPass[] = "com.tabonx.skyroom.hidden";

static NSString *Quoted(NSString *path) {
  NSString *s = SRRealPath(path);
  s = [[s stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
  return [NSString stringWithFormat:@"\"%@\"", s];
}
static NSString *Subpaths(NSArray<NSString *> *paths) {
  NSMutableString *s = [NSMutableString string];
  for (NSString *p in paths) {
    [s appendFormat:@" (subpath %@)", Quoted(p)];
  }
  return s;
}

static NSArray<NSString *> *Named(NSArray<NSString *> *argv) {   // files and folders among an app's arguments
  return [[argv subarrayWithRange:NSMakeRange(1, argv.count - 1)] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *arg, id b) {
    return arg.absolutePath && [NSFileManager.defaultManager fileExistsAtPath:arg];
  }]];
}
static NSArray<NSString *> *Confined(NSArray<NSString *> *argv, NSString *profile, NSMutableArray<NSString *> *env) {
  for (NSUInteger i = 0; i < env.count; i++) {
    if ([env[i] hasPrefix:@"DYLD_"]) {
      env[i] = [@"SIMBOX_" stringByAppendingString:env[i]];
    }
  }
  return [@[ SREnvironment.simboxPath, profile ] arrayByAddingObjectsFromArray:argv];
}

@implementation SRIsolation

+ (BOOL)wantedBy:(NSArray<NSString *> *)env {
  return [env containsObject:@"SANDBOX=1"];
}

+ (NSArray<NSString *> *)isolate:(NSArray<NSString *> *)argv home:(NSString *)home shared:(NSString *)shared
                           files:(NSArray<NSString *> *)files env:(NSMutableArray<NSString *> *)env {
  NSString *exe = argv.firstObject, *dir = exe.stringByDeletingLastPathComponent;
  NSMutableArray *readable = [NSMutableArray arrayWithObjects:[dir.pathExtension isEqualToString:@"app"] ? dir : exe,
                              [SREnvironment libraryDirectory], nil];
  NSMutableArray *writable = [@[ home, [SREnvironment metricsDirectory] ] mutableCopy];
  [writable addObjectsFromArray:files ?: @[]];
  NSString *root = nil;
  for (NSString *kv in env) {
    NSRange eq = [kv rangeOfString:@"="];
    NSString *value = eq.length ? [kv substringFromIndex:NSMaxRange(eq)] : @"";
    if ([kv hasPrefix:@"SIMULATOR_ROOT="]) {
      root = value;
    }
    // what the user told the app or SkyRoom to read
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="] || [kv hasPrefix:@"DYLD_FRAMEWORK_PATH="] || [kv hasPrefix:@"DYLD_LIBRARY_PATH="]) {
      [readable addObjectsFromArray:[value componentsSeparatedByString:@":"]];
    } else if (([kv hasPrefix:@"AUDIO_INPUT="] || [kv hasPrefix:@"CAMERA_INPUT="] || [kv hasPrefix:@"NETWORK_REPLAY="] || [kv hasPrefix:@"SKYROOM_TEST_RUNNER="]) && value.absolutePath) {
      [readable addObject:value];
    } else if ([kv hasPrefix:@"NETWORK_RECORD="] && value.absolutePath) {
      [writable addObject:value];
    }
  }
  [readable addObjectsFromArray:Named(argv)];
  if (root) {
    [readable addObject:root];
  }
  // Later rules win. Files' metadata stays readable: paths are resolved through folders the app has no business in.
  NSString *profile = [NSString stringWithFormat:
      @"(version 1)\n(allow default)\n"
       "(deny file-write*)\n(deny file-read* network-outbound (subpath \"/Users\") (subpath \"/Volumes\") (subpath \"/private/var/folders\") (subpath \"/private/tmp\"))\n"
       "(allow file-read-metadata)\n"
       "(allow file-write* (subpath \"/dev\"))\n"
       "(allow file-read* file-write* (subpath %@))\n"
       "(deny file-read* file-write* (subpath %@))\n(allow file-read-metadata (subpath %@))\n"
       "(allow file-read*%@)\n"
       "(allow file-read* file-write* network-outbound%@ (extension \"%s\"))\n"
       "(deny signal)\n(allow signal (target same-sandbox))\n",
      Quoted(shared), Quoted([[SREnvironment dataDirectory] stringByAppendingPathComponent:@"Containers/Data"]),
      Quoted([[SREnvironment dataDirectory] stringByAppendingPathComponent:@"Containers/Data"]), Subpaths(readable), Subpaths(writable), kExtension];
  return Confined(argv, profile, env);
}

+ (NSArray<NSString *> *)isolateMacApp:(NSArray<NSString *> *)argv home:(NSString *)home env:(NSMutableArray<NSString *> *)env {
  NSArray *writable = @[ home, [SREnvironment misfitsDirectory] ];
  NSMutableArray *readable = [writable mutableCopy];
  for (NSString *path in Named(argv)) {
    [readable addObjectsFromArray:SRIsClosed(path) ? @[] : @[ path ]];
  }
  for (NSString *kv in env) {
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="]) {
      [readable addObjectsFromArray:[[kv substringFromIndex:22] componentsSeparatedByString:@":"]];
    }
  }
  // The sandbox doesn't cover what macOS's services do for an app. So it reaches only these, which show nothing, ask the user for nothing
  // and keep nothing for them. coreaudiod isn't one: it asks for the microphone itself, in the name of SkyRoom.
  // Each string stays under the 1023 characters that one of a profile takes.
  NSMutableString *services = [NSMutableString string];
  for (NSString *names in @[
         @"windowserver\\.active|window_proxies|CARenderServer|CoreDisplay\\.(master|Notification)|colorsync.*|cvmsServ|gpumemd\\.source",
         @"CoreServices\\.coreservicesd|coreservices\\.(launchservicesd|appleevents)|lsd\\.mapdb|iconservices(\\.store)?|fonts|FontObjectsServer|pluginkit\\.pkd|pbs\\.fetch_services|quicklook\\.ThumbnailsAgent",
         @"system\\.(notification_center|logger|libinfo\\.muser|(DirectoryService|opendirectoryd)\\..*)|logd(\\.events)?|diagnosticd|analyticsd(\\.messagetracer)?|bsd\\.dirhelper",
         @"FSEvents|FileCoordination|secinitd|xpc\\.activity\\.unmanaged|appsleep|cache_delete\\.public|SystemConfiguration\\.(configd|DNSConfiguration|NetworkInformation)|trustd(\\.agent)?|TrustEvaluationAgent",
         @"cfnetwork\\.cfnetworkagent|nsurlsessiond|nehelper|geod|audio\\.AudioComponentRegistrar|accessibility\\.voices|naturallanguaged|appleneuralengine",
         @"WebKit\\..*|MTLCompilerService|MPSGraphCompilerService|ANECompilerService|mlcompiler\\.services\\.compiler|ImageIOXPCService|CoreGraphics\\.CGPDFService|CGXPCServicesAgent|ColorSyncXPCAgent",
         @"audio\\.(AudioConverterService.*|InfoHelper|ComponentTagHelper|SandboxHelper)|coremedia\\.(videodecoder|videoencoder|pluginformatreader).*|SceneKit\\..*|scenekit\\.SCNSceneLoader|ModelIO\\.AssetLoader|USDLib\\.FormatLoader",
       ]) {
    [services appendFormat:@"\n  (global-name-regex #\"^com\\.apple\\.(%@)$\") (xpc-service-name-regex #\"^com\\.apple\\.(%@)$\")", names, names];
  }
  NSString *profile = [NSString stringWithFormat:
      @"(version 1)\n(allow default)\n"
       "(deny file-write* (subpath %@))\n(deny file-read* file-write*%@)\n(allow file-read-metadata)\n"
       "(allow file-read*%@)\n(allow file-write*%@)\n"
       "(allow file-read* file-write* (extension \"%s\"))\n"
       "(allow file-read* (require-all (subpath %@) (extension \"com.apple.app-sandbox.read\")))\n"   // single files, for the maps of some cities
       "(deny lsopen appleevent-send device-microphone device-camera)\n"
       "(deny network-outbound (literal \"/private/var/run/cupsd\") (remote tcp \"localhost:631\"))\n"
       "(deny iokit-open (iokit-user-client-class-regex #\"HID|Multitouch|Actuator\"))\n"   // the keyboard, the mouse, the trackpad and every other input device
       "(deny signal)\n(allow signal (target same-sandbox))\n"
       "(deny mach-lookup (global-name-regex #\"^com\\.apple\\.|^org\\.h5l\\.|_OpenStep$\") (xpc-service-name-regex #\"^com\\.apple\\.\"))\n"
       "(allow mach-lookup%@)\n"
       "(deny mach-lookup (require-all (global-name \"com.apple.windowserver.active\") (require-not (extension \"%s\"))))\n",
      Quoted(RealHome()), Subpaths(SRClosedFolders()), Subpaths(readable), Subpaths(writable), kExtension,
      Quoted([RealHome() stringByAppendingPathComponent:@"Library/Containers/com.apple.geod"]), services, kPass];
  char *pass = sandbox_extension_issue_generic(kPass, 0);
  [env addObject:[@"SKYROOM_PASS=" stringByAppendingString:pass ? @(pass) : @""]];
  free(pass);
  return Confined(argv, profile, env);
}

+ (NSString *)tokenForPath:(NSString *)path {
  char *token = sandbox_extension_issue_file(kExtension, path.fileSystemRepresentation, 0);
  NSString *s = token ? @(token) : nil;
  free(token);
  return s;
}
+ (NSArray<NSString *> *)tokensForMacAppToUse:(NSArray<NSString *> *)paths {
  NSMutableArray *all = [paths mutableCopy], *tokens = [NSMutableArray array];
  for (NSString *path in paths) {
    BOOL folder = NO;
    [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&folder];
    [all addObjectsFromArray:folder && ![NSWorkspace.sharedWorkspace isFilePackageAtPath:path] ? @[] : @[ path.stringByDeletingLastPathComponent ]];
  }
  for (NSString *path in all) {
    [tokens addObject:SRHoldsClosed(path) ? @"" : [self tokenForPath:path] ?: @""];
  }
  return tokens;
}
@end
