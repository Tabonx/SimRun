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

void SRLinksStart(void) {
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
