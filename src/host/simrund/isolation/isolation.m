// isolation.m — see isolation.h.
#import "isolation.h"
#import "device/environment.h"
#include <stdlib.h>

extern char *sandbox_extension_issue_file(const char *extension, const char *path, uint32_t flags);
static const char kExtension[] = "com.apple.app-sandbox.read-write";

// `path` as the kernel sees it (/private/tmp, not /tmp), also that of a file yet to be made.
static NSString *Real(NSString *path) {
  char real[PATH_MAX];
  if (path.length < 2) {
    return path;
  }
  if (realpath(path.fileSystemRepresentation, real)) {
    return @(real);
  }
  return [Real(path.stringByDeletingLastPathComponent) stringByAppendingPathComponent:path.lastPathComponent];
}
static NSString *Quoted(NSString *path) {
  NSString *s = Real(path);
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
  for (NSUInteger i = 0; i < env.count; i++) {
    NSString *kv = env[i];
    NSRange eq = [kv rangeOfString:@"="];
    NSString *value = eq.length ? [kv substringFromIndex:NSMaxRange(eq)] : @"";
    if ([kv hasPrefix:@"SIMULATOR_ROOT="]) {
      root = value;
    }
    // what the user told the app or SimRun to read
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="] || [kv hasPrefix:@"DYLD_FRAMEWORK_PATH="] || [kv hasPrefix:@"DYLD_LIBRARY_PATH="]) {
      [readable addObjectsFromArray:[value componentsSeparatedByString:@":"]];
    } else if (([kv hasPrefix:@"AUDIO_INPUT="] || [kv hasPrefix:@"CAMERA_INPUT="] || [kv hasPrefix:@"NETWORK_REPLAY="]) && value.absolutePath) {
      [readable addObject:value];
    } else if ([kv hasPrefix:@"NETWORK_RECORD="] && value.absolutePath) {
      [writable addObject:value];
    }
    if ([kv hasPrefix:@"DYLD_"]) {
      env[i] = [@"SIMBOX_" stringByAppendingString:kv];
    }
  }
  for (NSUInteger i = 1; i < argv.count; i++) {
    if (argv[i].absolutePath && [NSFileManager.defaultManager fileExistsAtPath:argv[i]]) {
      [readable addObject:argv[i]];
    }
  }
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
  NSString *box = [NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"simbox"];
  if (![NSFileManager.defaultManager isExecutableFileAtPath:box]) {
    box = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/simbox"];
  }
  return [@[ box, profile ] arrayByAddingObjectsFromArray:argv];
}

+ (NSString *)tokenForPath:(NSString *)path {
  char *token = sandbox_extension_issue_file(kExtension, path.fileSystemRepresentation, 0);
  NSString *s = token ? @(token) : nil;
  free(token);
  return s;
}
@end
