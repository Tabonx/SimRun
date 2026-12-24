#import "springboard.h"
#import <UIKit/UIKit.h>
#include "app.h"
#include "scenes/scenes.h"
#include "settings/settings.h"
#include "simns_proto.h"
#include "spi.h"
#include <signal.h>
#include <sys/wait.h>

@interface NSObject (SRWindowServer)
- (NSArray *)displays;
- (uint32_t)contextIdAtPosition:(CGPoint)position;
- (mach_port_t)taskNamePortOfContextId:(uint32_t)context;
@end

static xpc_connection_t gConnection;   // made and dropped on gQueue
static pid_t gPID;
static dispatch_queue_t gQueue;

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
static NSString *WriteRecord(NSString *home) {
  NSMutableDictionary *record = [Record(NSBundle.mainBundle, @"User", NSHomeDirectory()) mutableCopy];
  NSMutableDictionary *plugins = [NSMutableDictionary dictionary];
  NSString *folder = NSBundle.mainBundle.builtInPlugInsPath;
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
    NSBundle *b = [name.pathExtension isEqualToString:@"appex"] ? [NSBundle bundleWithPath:[folder stringByAppendingPathComponent:name]] : nil;
    if (b.bundleIdentifier) {
      NSMutableDictionary *plugin = [Record(b, @"PluginKitPlugin", [NSHomeDirectory() stringByAppendingPathComponent:[@"Library/SimRun/Extensions/" stringByAppendingString:b.bundleIdentifier]]) mutableCopy];
      plugin[@"PluginOwnerBundleID"] = NSBundle.mainBundle.bundleIdentifier;
      plugins[b.bundleIdentifier] = plugin;
    }
  }
  record[@"_LSBundlePlugins"] = plugins;
  [NSFileManager.defaultManager createDirectoryAtPath:home withIntermediateDirectories:YES attributes:nil error:NULL];
  NSString *path = [home stringByAppendingPathComponent:@"App.plist"];
  [record writeToFile:path atomically:YES];
  return path;
}

static NSString *Home(void) {
  return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/SimRun/SpringBoard"];
}
static NSArray<NSString *> *Environment(NSString *home) {
  NSString *tmp = [home stringByAppendingPathComponent:@"tmp/"];
  for (NSString *dir in @[ tmp, [home stringByAppendingPathComponent:@"Library/SpringBoard"] ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
  }
  return @[ [@"HOME=" stringByAppendingString:home], [@"CFFIXED_USER_HOME=" stringByAppendingString:home],
            [@"TMPDIR=" stringByAppendingString:tmp] ];
}

// A job of the runtime. Its services are there before it runs, as with launchd: SpringBoard looks up its own.
static NSDictionary *Load(NSString *label) {
  NSDictionary *job = [NSDictionary dictionaryWithContentsOfFile:[@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingFormat:@"/System/Library/LaunchDaemons/%@.plist", label]];
  NSDictionary *services = job[@"MachServices"];
  for (NSString *service in services) {
    if ([services[service] isKindOfClass:NSDictionary.class] && services[service][@"#IfFeatureFlagDisabled"]) {
      continue;   // a daemon of its own has it now
    }
    simns_name_msg_t m = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof m,
                                  .msgh_remote_port = bootstrap_port, .msgh_id = SIMNS_MSG_DECLARE } };
    strlcpy(m.name, service.UTF8String, sizeof m.name);
    mach_msg(&m.h, MACH_SEND_MSG, sizeof m, 0, MACH_PORT_NULL, MACH_MSG_TIMEOUT_NONE, MACH_PORT_NULL);
  }
  return job;
}
static pid_t Start(NSDictionary *job, SRRole role, const char *insert, NSString *home, NSArray<NSString *> *environment, mach_port_t *port) {
  NSString *program = [@(getenv("SIMULATOR_ROOT") ?: "") stringByAppendingPathComponent:job[@"Program"] ?: [job[@"ProgramArguments"] firstObject]];
  SRHelper h = { .path = program.fileSystemRepresentation, .role = role, .insert = insert,
                 .environment = [Environment(home) arrayByAddingObjectsFromArray:environment],
                 .inNamespace = YES, .timeoutSeconds = 30, .tag = "springboard" };
  return SRSpawnHelper(&h, port);
}

pid_t SRSpringBoardDaemon(NSString *label) {
  NSString *home = [Home() stringByAppendingPathComponent:label];
  [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
  mach_port_t unused = MACH_PORT_NULL;
  return Start(Load(label), SRRoleDaemon, "xpcservices.dylib", home, @[ [@"XPC_SERVICE_NAME=" stringByAppendingString:label] ], &unused);
}

static xpc_connection_t Connect(void) {
  if (gConnection) {
    return gConnection;
  }
  NSString *home = Home();
  for (NSString *records in @[ @"Library/BulletinBoard", @"Library/UserNotifications" ]) {   // the app has its own
    [NSFileManager.defaultManager removeItemAtPath:[home stringByAppendingPathComponent:records] error:NULL];
  }
  mach_port_t listener = MACH_PORT_NULL;
  pid_t pid = Start(Load(@"com.apple.SpringBoard"), SRRoleSpringBoard, "xpcservices.dylib:app.dylib", home,
                    @[ [@"SIMRUN_SHELL_APP=" stringByAppendingString:WriteRecord(home)] ], &listener);
  if (pid < 0) {
    return NULL;
  }
  gPID = pid;
  SRSpringBoardDaemon(@"com.apple.usernotificationsd");
  gConnection = sr_xpc_create_from_endpoint(xpc_endpoint_create_mach_port_4sim(listener));
  xpc_connection_set_target_queue(gConnection, gQueue);
  xpc_connection_set_event_handler(gConnection, ^(xpc_object_t event) {
    if (xpc_get_type(event) == XPC_TYPE_ERROR && gConnection) {
      int status = 0;
      waitpid(pid, &status, 0);
      fprintf(stderr, "[springboard] SpringBoard ended (status 0x%x)\n", status);
      gConnection = NULL;
      gPID = 0;
    } else if (xpc_get_type(event) == XPC_TYPE_DICTIONARY) {
      SRLinkPerform(gConnection, event);
    }
  });
  xpc_connection_activate(gConnection);
  return gConnection;
}

void SRSpringBoardAsk(NSString *operation, NSDictionary *args, SRSystemReply reply) {
  dispatch_async(gQueue, ^{
    xpc_connection_t c = Connect();
    if (!c) {
      reply(nil, @"SpringBoard didn't start, the app's log may say why");
      return;
    }
    SRLinkAsk(c, operation, args, reply);
  });
}

BOOL SRSpringBoardOn(void) {
  return [SRSetting(@"springboard") isEqualToString:@"on"];
}
pid_t SRSpringBoardPID(void) {
  return gPID;
}

BOOL SRSpringBoardIsAt(CGPoint point) {
  if (!gPID) {
    return NO;
  }
  UIScreen *screen = UIScreen.mainScreen;
  CGPoint p = [screen.coordinateSpace convertPoint:point toCoordinateSpace:screen.fixedCoordinateSpace];
  uint32_t context = [[SRRenderServer() displays].firstObject contextIdAtPosition:CGPointMake(p.x * screen.scale, p.y * screen.scale)];
  mach_port_t task = context ? [SRRenderServer() taskNamePortOfContextId:context] : MACH_PORT_NULL;
  mach_port_t shell = MACH_PORT_NULL;
  task_name_for_pid(mach_task_self(), gPID, &shell);
  return MACH_PORT_VALID(task) && task == shell;
}

void SRSpringBoardTouch(int finger, int phase, float x, float y) {
  SRSpringBoardAsk(@"touch", @{ @"finger": @(finger), @"phase": @(phase), @"x": @(x), @"y": @(y) }, ^(id value, NSString *error) {});
}

void SRSpringBoardStart(void) {
  if (SRProcessRole() == SRRoleSpringBoard) {
    SRShellProcessStart();
    return;
  }
  gQueue = dispatch_queue_create("dev.simrun.springboard", DISPATCH_QUEUE_SERIAL);
  SRSystemOn(@"springboard", ^(NSDictionary *args, SRSystemReply reply) {
    SRSpringBoardAsk(args[@"operation"], args, reply);
  });
}
