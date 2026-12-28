// links — URLs into the app: custom schemes as SpringBoard opens them, http(s) links as the universal links they are to
// an app with an associated domain. Running or not, the app gets them through its scene, as UIKit makes of the action.
// And URLs the app opens itself, which UIKit hands to LaunchServices: there is none here, and this app is the only one.
#import <UIKit/UIKit.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

@interface NSObject (SRLinks)
- (instancetype)initWithURL:(NSURL *)url;
- (instancetype)initWithURL:(NSURL *)url workspaceOriginatingProcess:(id)process;
+ (instancetype)processHandleForPID:(pid_t)pid bundleID:(NSString *)bundleID;
+ (void)buildWithUserActivity:(NSUserActivity *)activity completion:(void (^)(id action))completion;
@end

static BOOL SRDeclaresScheme(NSString *scheme) {
  for (NSDictionary *type in [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleURLTypes"]) {
    for (NSString *s in type[@"CFBundleURLSchemes"]) {
      if ([s caseInsensitiveCompare:scheme] == NSOrderedSame) {
        return YES;
      }
    }
  }
  return NO;
}

// applinks:example.com, applinks:*.example.com, applinks:example.com?mode=developer
BOOL SRIsAssociated(NSString *service, NSString *host) {
  NSString *prefix = [service stringByAppendingString:@":"];
  for (NSString *entry in SRAppEntitlements()[@"com.apple.developer.associated-domains"]) {
    if (![entry hasPrefix:prefix]) {
      continue;
    }
    NSString *domain = [[entry substringFromIndex:prefix.length] componentsSeparatedByString:@"?"].firstObject.lowercaseString;
    if ([domain isEqualToString:host.lowercaseString] ||
        ([domain hasPrefix:@"*."] && [host.lowercaseString hasSuffix:[domain substringFromIndex:1]])) {
      return YES;
    }
  }
  return NO;
}

// The BSAction that opens `text`, or why the app wouldn't get it. `made` may be called on another thread.
static void SRLinkAction(NSString *text, SRSystemMade made) {
  NSURL *url = [NSURL URLWithString:text ?: @""];
  if (!url.scheme) {
    made(nil, [NSString stringWithFormat:@"%@ isn't a URL", text]);
    return;
  }
  NSString *app = NSBundle.mainBundle.bundleIdentifier;
  if ([@[ @"http", @"https" ] containsObject:url.scheme.lowercaseString]) {
    if (!SRIsAssociated(@"applinks", url.host)) {
      made(nil, [NSString stringWithFormat:@"%@ would open in Safari: %@ has no associated domain applinks:%@", url.absoluteString, app, url.host]);
      return;
    }
    NSUserActivity *activity = [[NSUserActivity alloc] initWithActivityType:NSUserActivityTypeBrowsingWeb];
    activity.webpageURL = url;
    [NSClassFromString(@"UISActivityContinuationAction") buildWithUserActivity:activity completion:^(id action) {
      made(action, action ? nil : @"The link's activity can't be made");
      (void)activity;
    }];
    return;
  }
  if (!SRDeclaresScheme(url.scheme)) {
    made(nil, [NSString stringWithFormat:@"%@ doesn't declare the scheme %@ (CFBundleURLTypes in its Info.plist)", app, url.scheme]);
    return;
  }
  made([[NSClassFromString(@"UISOpenURLAction") alloc] initWithURL:url], nil);
}

// ---------------------------------------------------------------- URLs the app opens (iOS 27.2's Simulator)
static NSMutableArray<NSDictionary *> *gOpened;
static void SRNoteOpened(NSURL *url, BOOL opened) {
  @synchronized (UIApplication.class) {
    gOpened = gOpened ?: [NSMutableArray array];
    [gOpened addObject:@{ @"url": url.absoluteString ?: @"", @"opened": @(opened) }];
  }
}
NSArray<NSDictionary *> *SROpenedURLs(void) {
  @synchronized (UIApplication.class) {
    return [gOpened copy] ?: @[];
  }
}

static BOOL SRSystemOpens(NSURL *url) {   // in Safari, Settings, Messages, Maps, Files, Calendar, Photos
  return [@[ @"http", @"https", @"app-settings", @"sms", @"maps", @"shareddocuments", @"calshow", @"photos-redirect", @"file" ]
      containsObject:url.scheme.lowercaseString];
}

static NSError *SRNothingOpens(NSURL *url) {
  return [NSError errorWithDomain:NSOSStatusErrorDomain code:-10814 userInfo:@{   // kLSApplicationNotFoundErr
    NSLocalizedDescriptionKey: [NSString stringWithFormat:@"No app opens %@", url.absoluteString],
  }];
}

static BOOL sr_isApplicationAvailable(id self, SEL _cmd, NSURL *url, BOOL private, NSError **error) {
  if (url.scheme && (SRDeclaresScheme(url.scheme) || SRSystemOpens(url))) {
    return YES;
  }
  if (error) {
    *error = SRNothingOpens(url);
  }
  return NO;
}

static void sr_openURL(id self, SEL _cmd, NSURL *url, id configuration, void (^done)(id result, NSError *error)) {
  NSError *error = nil;
  BOOL opens = sr_isApplicationAvailable(self, _cmd, url, NO, &error);
  SRNoteOpened(url, opens);
  if (!opens) {
    SYSLOG("the app opened %s, which no app takes", url.absoluteString.UTF8String);
  }
  if (done) {
    done(opens ? @{} : nil, error);
  }
  if (!opens) {
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{   // after the app's completion handler
    if (SRDeclaresScheme(url.scheme)) {
      id process = [NSClassFromString(@"BSProcessHandle") processHandleForPID:getpid() bundleID:NSBundle.mainBundle.bundleIdentifier];
      SRDeliverAction([[NSClassFromString(@"UISOpenURLAction") alloc] initWithURL:url workspaceOriginatingProcess:process], YES, nil);
    } else {
      SYSLOG("the app opened %s: another app would be in front now, so this one is in the background", url.absoluteString.UTF8String);
      SRSystemPerform(@"background", @{ @"home": @(!getenv("SIMRUN_AUTOMATION_SUPPORT")) }, ^(id value, NSString *failure) {});
    }
  });
}
static id sr_openURLNow(id self, SEL _cmd, NSURL *url, id configuration, NSError **error) {
  __block NSError *failure = nil;
  sr_openURL(self, _cmd, url, configuration, ^(id result, NSError *e) {
    failure = e;
  });
  if (error) {
    *error = failure;
  }
  return failure ? nil : @{};
}

static void sr_openAppLink(id self, SEL _cmd, NSURL *url, id configuration, void (^done)(BOOL opened, NSError *error)) {
  SRNoteOpened(url, NO);
  SYSLOG("the app opened %s as a universal link only, which no app takes", url.absoluteString.UTF8String);
  done(NO, SRNothingOpens(url));
}

static void SRReplace(Class class, NSString *name, IMP with, const char *types) {
  Method method = SRMethod(class, NSSelectorFromString(name), types);
  if (method) {
    method_setImplementation(method, with);
  }
}

void SRLinksStart(void) {
  Class workspace = NSClassFromString(@"LSApplicationWorkspace");
  SRReplace(workspace, @"isApplicationAvailableToOpenURL:includePrivateURLSchemes:error:", (IMP)sr_isApplicationAvailable, "B@:@B^@");
  SRReplace(workspace, @"openURL:configuration:completionHandler:", (IMP)sr_openURL, "v@:@@@?");
  SRReplace(workspace, @"openURL:configuration:error:", (IMP)sr_openURLNow, "@@:@@^@");
  SRReplace(object_getClass(NSClassFromString(@"LSAppLink")), @"openWithURL:configuration:completionHandler:", (IMP)sr_openAppLink, "v@:@@@?");
  SRSystemOnLaunch(@"openurl", ^(NSDictionary *args, SRSystemMade made) {
    SRLinkAction(args[@"url"], made);
  });
  SRSystemOn(@"openurl", ^(NSDictionary *args, SRSystemReply reply) {
    SRLinkAction(args[@"url"], ^(id action, NSString *error) {
      if (error) {
        reply(nil, error);
        return;
      }
      SRDeliverAction(action, YES, ^{
        reply(nil, nil);
      });
    });
  });
}
