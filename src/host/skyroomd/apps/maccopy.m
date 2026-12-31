// maccopy.m — see maccopy.h.
#import "maccopy.h"
#import "appcopy.h"
#import "device/environment.h"
#import <AppKit/AppKit.h>
#include <Security/Security.h>
#include <signal.h>

// <temporary folder>/<SkyRoom>.mac/<pid of the server>-<name>
static NSString *Runs(void) {
  char temporary[PATH_MAX], real[PATH_MAX];
  confstr(_CS_DARWIN_USER_TEMP_DIR, temporary, sizeof temporary);
  return [@(realpath(temporary, real) ?: temporary) stringByAppendingPathComponent:[SRAppID() stringByAppendingString:@".mac"]];
}

// What the app has in its signature and the copy signed here can't: macOS would kill it at its start for an entitlement that takes a
// provisioning profile. src/mac/entitlements.m answers with it. Returns the entitlements for a service that the app doesn't get.
static NSArray<NSString *> *KeepSignature(NSString *app, NSString *file) {
  extern const CFStringRef kSecCodeInfoEntitlementsDER;
  SecStaticCodeRef code = NULL;
  CFDictionaryRef info = NULL;
  if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code) == errSecSuccess) {
    SecCodeCopySigningInformation(code, kSecCSSigningInformation | kSecCSInternalInformation, &info);
    CFRelease(code);
  }
  NSDictionary *signature = CFBridgingRelease(info);
  NSArray *kept = @[ (__bridge id)kSecCodeInfoTeamIdentifier, (__bridge id)kSecCodeInfoEntitlements, (__bridge id)kSecCodeInfoEntitlementsDict, (__bridge id)kSecCodeInfoEntitlementsDER ];
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *key in kept) {
    found[key] = signature[key];
  }
  [found writeToFile:file atomically:NO];
  NSPredicate *restricted = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'com.apple.developer.' OR SELF == 'keychain-access-groups' OR SELF BEGINSWITH 'com.apple.private.'"];
  NSPredicate *answered = [NSPredicate predicateWithFormat:@"SELF MATCHES 'com.apple.developer.(icloud|ubiquity|aps|team)-.*'"];
  NSPredicate *missing = [NSCompoundPredicate andPredicateWithSubpredicates:@[ restricted, [NSCompoundPredicate notPredicateWithSubpredicate:answered] ]];
  NSDictionary *entitlements = signature[(__bridge id)kSecCodeInfoEntitlementsDict];
  return [[entitlements.allKeys filteredArrayUsingPredicate:missing] sortedArrayUsingSelector:@selector(compare:)];
}

NSString *SRMacCopy(NSString *app, NSString *name, NSArray<NSString *> **lacks, NSString **error) {
  NSString *folder = [Runs() stringByAppendingPathComponent:[NSString stringWithFormat:@"%d-%@", getpid(), name]];
  NSError *e = nil;
  if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:&e]) {
    *error = e.localizedDescription;
    return nil;
  }
  NSMutableArray<NSString *> *left = [NSMutableArray array];
  NSString *problem = SRCopyApp(app, [folder stringByAppendingPathComponent:app.lastPathComponent], ^BOOL(NSString *inside) {
    BOOL runsOutside = [@[ @"xpc", @"appex", @"systemextension" ] containsObject:inside.pathExtension];
    if (runsOutside) {
      [left addObject:inside.lastPathComponent];
    }
    return runsOutside;
  }, ^NSString *(NSString *path, BOOL machO) {
    return nil;
  });
  if (problem) {
    SRDeleteMacRun(folder);
    *error = [NSString stringWithFormat:@"Couldn't make a copy of this app that runs here: %@", problem];
    return nil;
  }
  NSArray<NSString *> *entitlements = KeepSignature(app, [folder stringByAppendingPathComponent:@"signature"]);
  NSMutableArray *all = [NSMutableArray array];
  if (left.count) {
    [all addObject:[@"extensions and XPC services, which macOS would run outside SkyRoom: " stringByAppendingString:[left componentsJoinedByString:@", "]]];
  }
  if (entitlements.count) {
    [all addObject:[@"entitlements that need Apple's signature: " stringByAppendingString:[entitlements componentsJoinedByString:@", "]]];
  }
  *lacks = all;
  return folder;
}

void SRDeleteMacRun(NSString *folder) {
  if (!folder) {
    return;
  }
  NSString *list = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:@"pasteboards"] encoding:NSUTF8StringEncoding error:nil];
  for (NSString *name in [list componentsSeparatedByString:@"\n"]) {
    if ([name hasPrefix:[folder.lastPathComponent stringByAppendingString:@" "]]) {   // the app can write there, too
      [[NSPasteboard pasteboardWithName:name] releaseGlobally];
    }
  }
  [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

void SRDeleteMacRunsLeftBehind(void) {
  NSString *runs = Runs();
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:runs error:nil]) {
    pid_t server = name.intValue;
    if (server > 0 && server != getpid() && kill(server, 0) && errno == ESRCH) {
      SRDeleteMacRun([runs stringByAppendingPathComponent:name]);
    }
  }
}
