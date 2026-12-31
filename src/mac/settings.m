// settings.m — skyroom set and app.set(). SKYROOM_SETTINGS (skyroom run --set) has the ones to start with, one key=value per line. The next
// launch starts with those again.
#import "mac.h"
#include "script/script.h"
#import <objc/runtime.h>

// What HIToolbox tells this process of the appearance of the Mac: 0 is the user's. AppKit asks it at its start and hears of each change, so
// an app that follows the Mac follows this, and one with an appearance of its own keeps that.
extern void _HIMenuBarSetAppearanceOverride(int appearance);
@interface NSAppearance (SRSystem)
+ (id)_systemAppearanceProxy;
- (void)_menuBarAppearanceChanged:(NSNotification *)change;
@end

static NSString *gAppearance;   // nil: the user's

// AppKit would tell each app on the Mac of it.
static void Set(int appearance) {
  Method post = class_getInstanceMethod(NSDistributedNotificationCenter.class, @selector(postNotificationName:object:userInfo:options:));
  IMP posts = method_setImplementation(post, (IMP)SRNothing);
  _HIMenuBarSetAppearanceOverride(appearance);
  method_setImplementation(post, posts);
  if (NSApp) {
    [NSAppearance._systemAppearanceProxy _menuBarAppearanceChanged:[NSNotification notificationWithName:@"AppearanceChanged" object:nil]];
  }
}

static NSString *Change(NSDictionary<NSString *, NSString *> *changes) {
  NSDictionary<NSString *, NSNumber *> *appearances = @{ @"default": @0, @"light": @1, @"dark": @2 };
  for (NSString *key in changes) {
    if (![key isEqual:@"appearance"]) {
      return [NSString stringWithFormat:@"no setting %@ in a macOS app so far; there is appearance", key];
    }
    if (!appearances[changes[key]]) {
      return [NSString stringWithFormat:@"%@ can't be %@; it is light, dark or default", key, changes[key]];
    }
  }
  NSString *appearance = changes[@"appearance"];
  if (appearance) {
    gAppearance = [appearance isEqual:@"default"] ? nil : appearance;
    Set(appearances[appearance].intValue);
  }
  return nil;
}

void SRMacStartSettings(void) {
  NSMutableDictionary *changes = [NSMutableDictionary dictionary];
  for (NSString *line in [@(getenv("SKYROOM_SETTINGS") ?: "") componentsSeparatedByString:@"\n"]) {
    NSRange eq = [line rangeOfString:@"="];
    if (eq.location != NSNotFound) {
      changes[[line substringToIndex:eq.location]] = [line substringFromIndex:NSMaxRange(eq)];
    }
  }
  NSString *problem = Change(changes);
  if (problem) {
    SRMacEnd(problem);
  }
}

void SRMacInstallSettings(JSValue *settings) {
  settings[@"get"] = ^JSValue *(void) {
    return SRToJS(gAppearance ? @{ @"appearance": gAppearance } : @{});
  };
  settings[@"set"] = ^id(JSValue *changes) {
    NSDictionary *pairs = changes.isObject ? [changes toDictionary] : nil;
    if (!pairs.count) {
      return SRThrow(@"app.set takes the settings and their values, such as { appearance: \"dark\" }");
    }
    NSMutableDictionary *strings = [NSMutableDictionary dictionary];
    [pairs enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
      strings[key] = [value description];
    }];
    NSString *problem = Change(strings);
    return problem ? SRThrow(problem) : nil;
  };
}
