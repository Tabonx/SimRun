// links — URLs into the app: custom schemes as SpringBoard opens them, http(s) links as the universal links they are to
// an app with an associated domain. Running or not, the app gets them through its scene, as UIKit makes of the action.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

@interface NSObject (SRLinks)
- (instancetype)initWithURL:(NSURL *)url;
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
static BOOL SRIsAssociated(NSString *host) {
  for (NSString *entry in SRAppEntitlements()[@"com.apple.developer.associated-domains"]) {
    if (![entry hasPrefix:@"applinks:"]) {
      continue;
    }
    NSString *domain = [[entry substringFromIndex:9] componentsSeparatedByString:@"?"].firstObject.lowercaseString;
    if ([domain isEqualToString:host.lowercaseString] ||
        ([domain hasPrefix:@"*."] && [host.lowercaseString hasSuffix:[domain substringFromIndex:1]])) {
      return YES;
    }
  }
  return NO;
}

// The BSAction that opens `text`, or why the app wouldn't get it. `made` may be called on another thread.
static void SRLinkAction(NSString *text, void (^made)(id action, NSString *error)) {
  NSURL *url = [NSURL URLWithString:text ?: @""];
  if (!url.scheme) {
    made(nil, [NSString stringWithFormat:@"%@ isn't a URL", text]);
    return;
  }
  NSString *app = NSBundle.mainBundle.bundleIdentifier;
  if ([@[ @"http", @"https" ] containsObject:url.scheme.lowercaseString]) {
    if (!SRIsAssociated(url.host)) {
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

static NSString *gLaunchProblem;

NSSet *SRSystemLaunchActions(void) {
  const char *json = getenv("SYSTEM_LAUNCH");
  if (!json) {
    return nil;
  }
  NSDictionary *launch = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:NULL];
  unsetenv("SYSTEM_LAUNCH");
  __block id action = nil;
  dispatch_semaphore_t done = dispatch_semaphore_create(0);
  void (^made)(id, NSString *) = ^(id a, NSString *error) {
    gLaunchProblem = error;
    action = a;
    dispatch_semaphore_signal(done);
  };
  if ([launch[@"name"] isEqual:@"openurl"]) {
    SRLinkAction(launch[@"args"][@"url"], made);
  } else {
    made(nil, [NSString stringWithFormat:@"nothing launches an app for %@", launch[@"name"]]);
  }
  dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
  return action ? [NSSet setWithObject:action] : nil;
}

void SRLinksStart(void) {
  SRSystemOn(@"launched", ^(NSDictionary *args, SRSystemReply reply) {
    reply(nil, gLaunchProblem);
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
