// location — where the device is, and the app's right to know it.
#import <Foundation/Foundation.h>
#import <CoreLocation/CLLocationManager.h>
#include <dlfcn.h>
#include <notify.h>
#import "app.h"
#import "system/system.h"

// LaunchServices knows no apps here: locationd.dylib finds an app's bundle by its identifier in this directory.
static void SRRegisterApp(void) {
  NSBundle *app = NSBundle.mainBundle;
  NSString *shared = NSProcessInfo.processInfo.environment[@"SIMULATOR_SHARED_RESOURCES_DIRECTORY"];
  if (!app.bundleIdentifier || !shared) {
    return;
  }
  NSString *dir = [shared stringByAppendingPathComponent:@"Library/SimRun/Apps"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
  [app.bundlePath writeToFile:[dir stringByAppendingPathComponent:app.bundleIdentifier] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

void SRLocationTellState(BOOL foreground) {
  static int token = NOTIFY_TOKEN_INVALID;
  const char *name = [@"dev.simrun.app." stringByAppendingString:NSBundle.mainBundle.bundleIdentifier ?: @""].UTF8String;
  if (token != NOTIFY_TOKEN_INVALID || !notify_register_check(name, &token)) {
    notify_set_state(token, (uint64_t)getpid() << 1 | foreground);
    notify_post(name);
  }
}

// ---------------------------------------------------------------- where the device is
// locationd simulates it, as it does for simctl location: through CLSimulationManager, for every app.
@interface NSObject (SRCoreLocation)
+ (int)authorizationStatusForBundleIdentifier:(NSString *)identifier;
+ (void)setAuthorizationStatusByType:(int)status forBundleIdentifier:(NSString *)identifier;
+ (void)resetLocationAuthorizationForBundleId:(NSString *)identifier orBundlePath:(NSString *)path;
- (void)stopLocationSimulation;
- (void)clearSimulatedLocations;
- (void)setLocationSpeed:(double)metresPerSecond;
- (void)setLocationInterval:(double)seconds;
- (void)setLocationDistance:(double)metres;
- (void)setLocationDeliveryBehavior:(uint8_t)behavior;
- (void)setLocationRepeatBehavior:(uint8_t)behavior;
- (void)appendSimulatedLocation:(id)location;
- (void)startLocationSimulation;
- (void)isSimulationRunningWithReply:(void (^)(BOOL running))reply;
- (id)initWithCoordinate:(CLLocationCoordinate2D)coordinate altitude:(double)altitude horizontalAccuracy:(double)horizontal verticalAccuracy:(double)vertical course:(double)course speed:(double)speed timestamp:(NSDate *)timestamp;
@end

static Class SRLocationManager(void) {
  dlopen("/System/Library/Frameworks/CoreLocation.framework/CoreLocation", RTLD_NOW);
  return NSClassFromString(@"CLLocationManager");
}

static double SRNumber(id value, double otherwise) {
  return [value isKindOfClass:NSNumber.class] ? [value doubleValue] : otherwise;
}
// `point`: { latitude, longitude, altitude, accuracy, course, speed }, the last four optional; nil if it isn't one.
static id SRPoint(NSDictionary *point) {
  double latitude = NAN, longitude = NAN;
  if ([point isKindOfClass:NSDictionary.class]) {
    latitude = SRNumber(point[@"latitude"], NAN);
    longitude = SRNumber(point[@"longitude"], NAN);
  }
  if (!(fabs(latitude) <= 90 && fabs(longitude) <= 180)) {
    return nil;
  }
  double accuracy = SRNumber(point[@"accuracy"], 5);
  return [[NSClassFromString(@"CLLocation") alloc] initWithCoordinate:(CLLocationCoordinate2D){ latitude, longitude }
                                                             altitude:SRNumber(point[@"altitude"], 0)
                                                   horizontalAccuracy:accuracy
                                                     verticalAccuracy:accuracy
                                                               course:SRNumber(point[@"course"], -1)
                                                                speed:SRNumber(point[@"speed"], -1)
                                                            timestamp:NSDate.date];
}

enum { kStayAtLast = 0, kPassPoints = 2 };   // CLSimulationManager's delivery behaviors

static void SRSimulateLocation(NSDictionary *args, SRSystemReply reply) {
  static id manager;
  if (!manager) {
    SRLocationManager();
    manager = [NSClassFromString(@"CLSimulationManager") new];
  }
  NSArray *points = args[@"route"] ?: args[@"latitude"] ? @[ args ] : @[];
  NSMutableArray *locations = [NSMutableArray array];
  for (NSDictionary *point in points) {
    id location = SRPoint(point);
    if (!location) {
      reply(nil, [NSString stringWithFormat:@"%@ isn't a place on Earth: latitude -90 to 90, longitude -180 to 180", point]);
      return;
    }
    [locations addObject:location];
  }
  [manager stopLocationSimulation];
  [manager clearSimulatedLocations];
  if (locations.count) {
    // a route: a fix each second, on the way between the points at this speed
    BOOL route = args[@"route"] != nil;
    [manager setLocationDeliveryBehavior:route ? kPassPoints : kStayAtLast];
    [manager setLocationInterval:SRNumber(args[@"interval"], 1)];
    [manager setLocationSpeed:route ? SRNumber(args[@"speed"], 20) : 0];
    for (id location in locations) {
      [manager appendSimulatedLocation:location];
    }
    [manager startLocationSimulation];
  }
  [manager isSimulationRunningWithReply:^(BOOL running) {
    reply(nil, running == (locations.count > 0) ? nil : @"locationd doesn't take the location");
  }];
}

// ---------------------------------------------------------------- the app's right to know it
int SRLocationAuthorization(void) {
  return [SRLocationManager() authorizationStatusForBundleIdentifier:NSBundle.mainBundle.bundleIdentifier];
}
void SRAuthorizeLocation(int status) {
  NSString *me = NSBundle.mainBundle.bundleIdentifier;
  if (status == kCLAuthorizationStatusNotDetermined) {
    [SRLocationManager() resetLocationAuthorizationForBundleId:me orBundlePath:nil];
  } else {
    [SRLocationManager() setAuthorizationStatusByType:status forBundleIdentifier:me];
  }
}

void SRLocationStart(void) {
  SRRegisterApp();
  SRSystemOn(@"location", ^(NSDictionary *args, SRSystemReply reply) {
    SRSimulateLocation(args, reply);
  });
}
