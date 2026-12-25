// timezone — see timezone.h. Foundation and libc take the zone from TZ. The device's Darwin notifications would reach
// every app, so the app is told what they make of them.
#import "timezone.h"
#import <UIKit/UIKit.h>
#include <time.h>

@interface UIApplication (SRTimeZone)
- (void)significantTimeChange;
@end

BOOL SRTimeZoneExists(NSString *name) {
  return [NSTimeZone timeZoneWithName:name] != nil;
}

void SRTimeZoneSet(NSString *name) {
  static NSString *launched;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const char *zone = getenv("TZ");
    launched = zone ? @(zone) : nil;
  });
  name = name ?: launched;
  if (name) {
    setenv("TZ", name.UTF8String, 1);
  } else {
    unsetenv("TZ");
  }
  tzset();
  [NSTimeZone resetSystemTimeZone];
}

void SRTimeZoneTell(void) {
  [NSNotificationCenter.defaultCenter postNotificationName:NSSystemTimeZoneDidChangeNotification object:nil];
  [NSNotificationCenter.defaultCenter postNotificationName:@"_UIApplicationSignificantTimeChangeNotification" object:UIApplication.sharedApplication];
  [UIApplication.sharedApplication significantTimeChange];
}
