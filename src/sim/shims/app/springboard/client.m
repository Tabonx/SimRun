#import "clock.h"
#import "springboard.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include "app.h"
#include "hid/hid.h"
#include "scenes/scenes.h"
#include "settings/settings.h"
#include "simns_proto.h"
#include "spi.h"
#include "statusbar/statusbar.h"
#include <signal.h>
#include <sys/wait.h>

@interface NSObject (SRWindowServer)
- (NSArray *)displays;
- (void)setSystemIdentifiers:(NSSet *)names;
- (uint32_t)contextIdAtPosition:(CGPoint)position;
- (mach_port_t)taskNamePortOfContextId:(uint32_t)context;
- (uint32_t)contextIdHostingContextId:(uint32_t)context;
- (CGPoint)convertPoint:(CGPoint)point toContextId:(uint32_t)context;
@end

static xpc_connection_t gConnection;   // made and dropped on gQueue
static pid_t gPID;
static NSMutableArray<NSNumber *> *gDaemons;   // that serve this SpringBoard
static dispatch_queue_t gQueue;
static _Atomic SRShown gShown;
static _Atomic BOOL gAsks;   // the app has asked the user something that SpringBoard may not show yet

// The app as installd would tell LaunchServices about it, with its extensions.
static NSDictionary *Record(NSBundle *bundle, NSString *type, NSString *container) {
  return @{
    @"ApplicationType": type,
    @"CFBundleIdentifier": bundle.bundleIdentifier ?: @"",
    @"CodeInfoIdentifier": bundle.bundleIdentifier ?: @"",
    @"SignerIdentity": @"Simulator",
    @"Path": bundle.bundlePath,
    @"Container": container,
    @"IsContainerized": @YES,
    @"EnvironmentVariables": @{ @"HOME": container, @"CFFIXED_USER_HOME": container, @"TMPDIR": [container stringByAppendingPathComponent:@"tmp"] },
    @"SignatureVersion": @132352,
    @"IsDeletable": @YES,
    @"LSInstallType": @1,
  };
}
static NSString *Home(void) {
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/SkyRoom/SpringBoard"];
}
static NSString *RecordFile(void) {
  return [Home() stringByAppendingPathComponent:@"App.plist"];
}
static NSBundle *TestRunner(void) {
  const char *path = getenv("SKYROOM_TEST_RUNNER");
  return path ? [NSBundle bundleWithPath:@(path)] : nil;
}
static void WriteRecord(void) {
  NSMutableDictionary *record = [Record(NSBundle.mainBundle, @"User", NSHomeDirectory()) mutableCopy];
  NSMutableDictionary *plugins = [NSMutableDictionary dictionary];
  NSString *folder = NSBundle.mainBundle.builtInPlugInsPath;
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
    NSBundle *b = [name.pathExtension isEqualToString:@"appex"] ? [NSBundle bundleWithPath:[folder stringByAppendingPathComponent:name]] : nil;
    if (b.bundleIdentifier) {
      NSMutableDictionary *plugin = [Record(b, @"PluginKitPlugin", SRExtensionHome(b)) mutableCopy];
      plugin[@"PluginOwnerBundleID"] = NSBundle.mainBundle.bundleIdentifier;
      plugins[b.bundleIdentifier] = plugin;
    }
  }
  record[@"_LSBundlePlugins"] = plugins;
  record[@"TestRunner"] = TestRunner() ? Record(TestRunner(), @"User", [Home() stringByAppendingPathComponent:@"TestRunner"]) : nil;
  [NSFileManager.defaultManager createDirectoryAtPath:Home() withIntermediateDirectories:YES attributes:nil error:NULL];
  [record writeToFile:RecordFile() atomically:YES];
}

static NSArray<NSString *> *Environment(NSString *home) {
  NSString *tmp = [home stringByAppendingPathComponent:@"tmp/"];
  for (NSString *dir in @[ tmp, [home stringByAppendingPathComponent:@"Library/SpringBoard"] ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
  }
  NSMutableArray *settings = [NSMutableArray array];
  [SRSettings() enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
    [settings addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
  }];
  return @[ [@"HOME=" stringByAppendingString:home], [@"CFFIXED_USER_HOME=" stringByAppendingString:home],
            [@"TMPDIR=" stringByAppendingString:tmp], [@"SKYROOM_SHELL_APP=" stringByAppendingString:RecordFile()],
            [@"SKYROOM_SETTINGS=" stringByAppendingString:[settings componentsJoinedByString:@"\n"]] ];
}

// SpringBoard's settings and Home Screen, the first time: the app comes first, before the apps of the system. Their widgets,
// which SpringBoard would put there, and a Spotlight that waits for a search only take processor time.
static void Prepare(NSString *home) {
  NSArray *apps = [@[ NSBundle.mainBundle.bundleIdentifier ] arrayByAddingObjectsFromArray:TestRunner() ? @[ TestRunner().bundleIdentifier ] : @[]];
  NSDictionary *files = @{
    @"Library/Preferences/com.apple.spotlightui.plist": @{ @"SPUIPrewarmSpotlightDisabled": @YES },
    @"Library/SpringBoard/IconState.plist": @{ @"buttonBar": @[ @"com.apple.mobilesafari", @"com.apple.MobileSMS" ], @"iconLists": @[ apps ] },
  };
  [files enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSDictionary *contents, BOOL *stop) {
    NSString *path = [home stringByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
      [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
      [contents writeToFile:path atomically:YES];
    }
  }];
}

static void Declare(NSString *service) {
  simns_name_msg_t m = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof m,
                                .msgh_remote_port = bootstrap_port, .msgh_id = SIMNS_MSG_DECLARE } };
  strlcpy(m.name, service.UTF8String, sizeof m.name);
  mach_msg(&m.h, MACH_SEND_MSG, sizeof m, 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
}

// A job of the runtime. Its services are there before it runs, as with launchd: SpringBoard looks up its own.
static NSDictionary *Load(NSString *label) {
  NSDictionary *job = [NSDictionary dictionaryWithContentsOfFile:[@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingFormat:@"/System/Library/LaunchDaemons/%@.plist", label]];
  NSDictionary *services = job[@"MachServices"];
  for (NSString *service in services) {
    if ([services[service] isKindOfClass:NSDictionary.class] && services[service][@"#IfFeatureFlagDisabled"]) {
      continue;   // a daemon of its own has it now
    }
    Declare(service);
  }
  return job;
}
static pid_t Start(NSDictionary *job, SRRole role, const char *insert, NSString *home, NSArray<NSString *> *environment, mach_port_t *port) {
  NSString *program = [@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingPathComponent:job[@"Program"] ?: [job[@"ProgramArguments"] firstObject]];
  SRHelper h = { .path = program.fileSystemRepresentation, .role = role, .insert = insert,
                 .environment = [Environment(home) arrayByAddingObjectsFromArray:environment],
                 .inNamespace = YES, .timeoutSeconds = 120, .fromTemplate = YES, .tag = "springboard" };
  return SRSpawnHelper(&h, port);
}

pid_t SRSpringBoardDaemon(NSString *label) {
  NSString *home = [Home() stringByAppendingPathComponent:label];
  [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
  mach_port_t unused = MACH_PORT_NULL;
  NSMutableArray *environment = [NSMutableArray arrayWithObject:[@"XPC_SERVICE_NAME=" stringByAppendingString:label]];
  NSString *insert = @{ @"com.apple.runningboardd": @"xpcservices.dylib:runningboardd.dylib", @"com.apple.linkd": @"xpcservices.dylib:linkd.dylib" }[label];
  if ([label isEqual:@"com.apple.chronod"]) {
    [environment addObject:[@"SIMULATOR_SHARED_RESOURCES_DIRECTORY=" stringByAppendingString:home]];
  }
  pid_t pid = Start(Load(label), SRRoleDaemon, (insert ?: @"xpcservices.dylib").UTF8String, home, environment, &unused);
  if (pid > 0) {
    SRWatchHelper(pid, YES);
  }
  return pid;
}

static void SetPID(pid_t pid) {   // tells xctest/target.m
  gPID = pid;
  [NSNotificationCenter.defaultCenter postNotificationName:@"SRSpringBoardProcess" object:@(pid ?: gAsks ? -1 : 0)];
}
void SRSpringBoardAsks(BOOL asks) {
  gAsks = asks;
  if (!gPID) {
    SetPID(0);
  }
}
static void EndDaemons(void) {
  for (NSNumber *daemon in gDaemons) {
    if (daemon.intValue > 0) {
      kill(daemon.intValue, SIGKILL);
      waitpid(daemon.intValue, NULL, 0);
    }
  }
  gDaemons = nil;
}
static void Ended(pid_t pid) {
  int status = 0;
  waitpid(pid, &status, 0);
  fprintf(stderr, "[springboard] SpringBoard ended (status 0x%x)\n", status);
  EndDaemons();
  SRWatchHelper(pid, NO);
  gConnection = NULL;
  SetPID(0);
}

static xpc_connection_t Connect(void) {
  if (gConnection) {
    return gConnection;
  }
  NSString *home = Home();
  for (NSString *records in @[ @"Library/BulletinBoard", @"Library/UserNotifications" ]) {   // the app has its own
    [NSFileManager.defaultManager removeItemAtPath:[home stringByAppendingPathComponent:records] error:NULL];
  }
  Prepare(home);
  WriteRecord();
  NSArray<NSString *> *daemons = @[ @"com.apple.runningboardd", @"com.apple.usernotificationsd" ], *widgets = @[];
  if (SRWidgetExtension()) {
    daemons = [daemons arrayByAddingObject:@"com.apple.liveactivitiesd"];
    BOOL intents = [SRWidgetExtension() URLForResource:@"Metadata" withExtension:@"appintents"] != nil;
    widgets = intents ? @[ @"com.apple.linkd", @"com.apple.chronod" ] : @[ @"com.apple.chronod" ];
  }
  for (NSString *label in [daemons arrayByAddingObjectsFromArray:widgets]) {
    Load(label);
  }
  Declare(SRContentService);
  // At once: SpringBoard waits for them as it starts.
  __block pid_t pid = -1;
  __block mach_port_t listener = MACH_PORT_NULL;
  NSMutableArray<NSNumber *> *pids = [NSMutableArray array];
  void (^startDaemon)(NSString *) = ^(NSString *label) {
    pid_t daemon = SRSpringBoardDaemon(label);
    @synchronized(pids) {
      [pids addObject:@(daemon)];
    }
  };
  dispatch_group_t group = dispatch_group_create();
  dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
  dispatch_group_async(group, queue, ^{
    NSMutableArray *insert = [@[ @"xpcservices.dylib", @"app.dylib" ] mutableCopy];
    if (getenv("CLOCK_SHARED")) {   // the app draws SpringBoard's layers, whose animations end by its clock
      [insert insertObject:@"determinism.dylib" atIndex:0];
    }
    if (getenv("SKYROOM_AUTOMATION_SUPPORT")) {
      [insert addObject:@"xctest.dylib"];
    }
    pid = Start(Load(@"com.apple.SpringBoard"), SRRoleSpringBoard, [insert componentsJoinedByString:@":"].UTF8String, home, @[], &listener);
    // Now SpringBoard has registered the app. chronod lists the extensions once, and those that come later wait until it
    // has given up on the system's.
    for (NSString *label in widgets) {
      startDaemon(label);
    }
  });
  for (NSString *label in daemons) {
    dispatch_group_async(group, queue, ^{
      startDaemon(label);
    });
  }
  dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
  gDaemons = pids;
  if (pid < 0) {
    EndDaemons();
    return NULL;
  }
  SetPID(pid);
  SRWatchHelper(pid, YES);
  gConnection = sr_xpc_create_from_endpoint(xpc_endpoint_create_mach_port_4sim(listener));
  xpc_connection_set_target_queue(gConnection, gQueue);
  xpc_connection_set_event_handler(gConnection, ^(xpc_object_t event) {
    if (xpc_get_type(event) == XPC_TYPE_ERROR && gConnection) {
      Ended(pid);
    } else if (xpc_get_type(event) == XPC_TYPE_DICTIONARY) {
      SRLinkPerform(gConnection, event);
    }
  });
  xpc_connection_activate(gConnection);
  return gConnection;
}

void SRSpringBoardShow(SRShown what, dispatch_block_t done) {
  dispatch_async(gQueue, ^{
    if (what == SRShownApp && !gConnection) {
      done();
      return;
    }
    gShown = what;
    SRSpringBoardAsk(@"show", @{ @"what": @(what), @"widgets": @(SRWidgetExtension() != nil) }, ^(id value, NSString *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        SRStatusBarSettle();
        done();
      });
    });
  });
}

void SRSpringBoardAsk(NSString *operation, NSDictionary *args, SRSystemReply reply) {
  dispatch_block_t release = SRHoldClock("SpringBoard", 120);
  SRSystemReply done = ^(id value, NSString *error) {
    release();
    reply(value, error);
  };
  dispatch_async(gQueue, ^{
    xpc_connection_t c = Connect();
    if (!c) {
      done(nil, @"SpringBoard didn't start, the app's log may say why");
      return;
    }
    SRLinkAsk(c, operation, args, done);
  });
}

void SRSpringBoardSettings(NSDictionary<NSString *, NSString *> *changes) {
  if (gPID) {
    SRSpringBoardAsk(@"settings", changes, ^(id value, NSString *error) {});
  }
}

BOOL SRSpringBoardIsShown(void) {
  return gShown != SRShownApp && gPID;
}
BOOL SRSpringBoardOn(void) {
  return [SRSetting(@"springboard") isEqualToString:@"on"];
}
pid_t SRSpringBoardPID(void) {
  return gPID;
}

static pid_t Owner(uint32_t context) {
  pid_t pid = 0;
  pid_for_task([SRRenderServer() taskNamePortOfContextId:context], &pid);
  return pid;
}
// The process that drew what is at `point`, and where that is in its own context.
static pid_t DrawnBy(CGPoint point, uint32_t *context, CGPoint *own) {
  UIScreen *screen = UIScreen.mainScreen;
  CGPoint p = [screen.coordinateSpace convertPoint:point toCoordinateSpace:screen.fixedCoordinateSpace];
  p = CGPointMake(p.x * screen.scale, p.y * screen.scale);
  NSObject *display = [SRRenderServer() displays].firstObject;
  *context = [display contextIdAtPosition:p];
  if (!*context) {
    return 0;
  }
  *own = [display convertPoint:p toContextId:*context];
  return Owner(*context);
}
BOOL SRSpringBoardIsAt(CGPoint point) {
  uint32_t context;
  CGPoint own;
  if (SRScenesScreen() != UIScreen.mainScreen) {   // it is on the cover of a phone that folds
    return NO;
  }
  if (!gPID || gShown != SRShownApp) {
    return gPID != 0;
  }
  DrawnBy(point, &context, &own);
  while (context && Owner(context) != gPID) {   // another process may draw in SpringBoard's window
    context = [SRRenderServer() contextIdHostingContextId:context];
  }
  return context != 0;
}

BOOL SRSpringBoardTransitioning(BOOL orDraws) {
  __block BOOL transitioning = NO;
  dispatch_semaphore_t answered = dispatch_semaphore_create(0);
  SRSpringBoardAsk(@"transitioning", @{ @"orDraws": @(orDraws) }, ^(id value, NSString *error) {
    transitioning = [value boolValue];
    dispatch_semaphore_signal(answered);
  });
  BOOL busy = dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC));
  return busy || transitioning;
}

void SRSpringBoardTouch(int finger, int phase, float x, float y, BOOL own) {
  if (!gPID) {
    return;
  }
  uint32_t context = 0;
  CGPoint at = CGPointZero;
  pid_t pid = own && phase == SRHID_TOUCH_BEGAN ? DrawnBy(CGPointMake(x, y), &context, &at) : 0;
  SRSpringBoardAsk(@"touch", @{ @"finger": @(finger), @"phase": @(phase), @"x": @(x), @"y": @(y), @"own": @(own),
                                @"pid": @(pid), @"context": @(context), @"ownX": @(at.x), @"ownY": @(at.y) }, ^(id value, NSString *error) {});
}

void SRSpringBoardAwaitForActivities(void) {
  if (!SRSpringBoardOn() || !SRWidgetExtension()) {
    return;
  }
  dispatch_semaphore_t ready = dispatch_semaphore_create(0);
  SRSpringBoardAsk(@"ready", @{}, ^(id value, NSString *error) {
    dispatch_semaphore_signal(ready);
  });
  dispatch_semaphore_wait(ready, DISPATCH_TIME_FOREVER);
}

void SRSpringBoardStart(void) {
  if (SRProcessRole() == SRRoleSpringBoard) {
    SRShellProcessStart();
    return;
  }
  if (SRProcessRole() == SRRoleSystemApp) {
    SRContentProcessStart();
    return;
  }
  gQueue = dispatch_queue_create("com.tabonx.skyroom.springboard", DISPATCH_QUEUE_SERIAL);
  SRSystemOn(@"touches-taken", ^(NSDictionary *args, SRSystemReply reply) {
    SRHIDTakeTouches();
    reply(nil, nil);
  });
  SRSystemOn(@"settings", ^(NSDictionary *args, SRSystemReply reply) {
    reply(nil, SRSettingsChange(args));
  });
  SRSystemOn(@"display-names", ^(NSDictionary *args, SRSystemReply reply) {
    [[[SRRenderServer() displays] firstObject] setSystemIdentifiers:[NSSet setWithArray:args[@"names"]]];
    reply(nil, nil);
  });
  SRSystemOn(@"springboard", ^(NSDictionary *args, SRSystemReply reply) {
    if (gAsks) {
      SRSpringBoardAsk(@"alert", @{}, ^(id value, NSString *error) {
        gAsks = NO;
        SRSpringBoardAsk(args[@"operation"], args, reply);
      });
    } else {
      SRSpringBoardAsk(args[@"operation"], args, reply);
    }
  });
}
