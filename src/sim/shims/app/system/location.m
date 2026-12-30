// location — where the device is, and the app's right to know it.
#import <Foundation/Foundation.h>
#import <CoreLocation/CLLocationManager.h>
#include <dlfcn.h>
#include <notify.h>
#import "app.h"
#import "springboard/springboard.h"
#import "system/system.h"

void SRLocationTellState(BOOL foreground) {
  static int token = NOTIFY_TOKEN_INVALID;
  const char *name = [@"com.tabonx.skyroom.app." stringByAppendingString:NSBundle.mainBundle.bundleIdentifier ?: @""].UTF8String;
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
  NSArray *points = args[@"route"] ?: args.count ? @[ args ] : @[];
  NSMutableArray *locations = [NSMutableArray array];
  for (NSDictionary *point in points) {
    id location = SRPoint(point);
    if (!location) {
      reply(nil, @"a place takes a latitude from -90 to 90 and a longitude from -180 to 180");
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
  if (![manager respondsToSelector:@selector(isSimulationRunningWithReply:)]) {   // iOS 26
    SRConditionsTell(@"location", args);
    reply(nil, nil);
    return;
  }
  [manager isSimulationRunningWithReply:^(BOOL running) {
    BOOL taken = running == (locations.count > 0);
    if (taken || !running) {
      SRConditionsTell(@"location", running ? args : @{});   // the one before is gone either way
    }
    reply(nil, taken ? nil : @"locationd doesn't take the location");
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

// locationd.dylib brings locationd's question here, for the user to answer in the app's SpringBoard.
static void SRLocationAnswer(NSString *name, uint64_t response) {
  int token;
  name = [name stringByAppendingString:@".answer"];
  if (!notify_register_check(name.UTF8String, &token)) {
    notify_set_state(token, response);
    notify_post(name.UTF8String);
    notify_cancel(token);
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{   // once locationd has it
    SRConditionsTellPrivacy();
  });
}
static void SRLocationQuestion(NSString *name) {
  NSString *file = [@(getenv("SIMULATOR_SHARED_RESOURCES_DIRECTORY") ?: "") stringByAppendingPathComponent:[@"Library/SkyRoom" stringByAppendingPathComponent:name]];
  NSDictionary *question = [NSDictionary dictionaryWithContentsOfFile:file];
  [NSFileManager.defaultManager removeItemAtPath:file error:NULL];
  if (!question || !SRSpringBoardOn()) {
    SRLocationAnswer(name, 2);
    return;
  }
  SRSpringBoardAsks(YES);
  SRSpringBoardAsk(@"question", question, ^(id response, NSString *error) {
    if (error) {
      fprintf(stderr, "[location] can't ask: %s\n", error.UTF8String);
    }
    SRSpringBoardAsks(NO);
    SRLocationAnswer(name, [response unsignedLongLongValue]);
  });
}

void SRLocationStart(void) {
  static int token;
  NSString *question = [NSString stringWithFormat:@"com.tabonx.skyroom.location.%d", getpid()];
  notify_register_dispatch(question.UTF8String, &token, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(int token) {
    SRLocationQuestion(question);
  });
  SRSystemOn(@"location", ^(NSDictionary *args, SRSystemReply reply) {
    SRSimulateLocation(args, reply);
  });
}
