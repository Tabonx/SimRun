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

// Those that take a provisioning profile, which a copy signed here can't have: macOS would kill it at its start.
static NSArray<NSString *> *RestrictedEntitlements(NSString *app) {
  SecStaticCodeRef code = NULL;
  CFDictionaryRef info = NULL;
  if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code) == errSecSuccess) {
    SecCodeCopySigningInformation(code, kSecCSSigningInformation, &info);
    CFRelease(code);
  }
  NSDictionary *signature = CFBridgingRelease(info), *entitlements = signature[(__bridge id)kSecCodeInfoEntitlementsDict];
  NSPredicate *restricted = [NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'com.apple.developer.' OR SELF == 'keychain-access-groups' OR SELF BEGINSWITH 'com.apple.private.'"];
  return [[entitlements.allKeys filteredArrayUsingPredicate:restricted] sortedArrayUsingSelector:@selector(compare:)];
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
  NSArray<NSString *> *entitlements = RestrictedEntitlements(app);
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
