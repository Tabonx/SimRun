// widgets — the app's widgets as images: starts its widget extension, with widgets.dylib in it, which draws the entries
// of their timelines (shims/widgets), and ends it again.
#import <UIKit/UIKit.h>
#include <crt_externs.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <objc/runtime.h>
#include <signal.h>
#include <sys/wait.h>
#import "app.h"
#include "scenes/scenes.h"
#include "spi.h"
#include "springboard/springboard.h"
#import "system/system.h"

// In the extension: its own entry point, that of the type marked @main (a relative reference in the executable). The
// executable starts at NSExtensionMain, which would check in with launchd first.
BOOL SRExtensionProgram(int argc, char *argv[]) {
  unsigned long size = 0;
  uint8_t *entry = getsectiondata(_NSGetMachExecuteHeader(), "__TEXT", "__swift5_entry", &size);
  if (!entry || size < sizeof(int32_t)) {
    return NO;
  }
  SRInstallApplicationRecord();   // for AppIntents
  ((int (*)(int, char *[]))(entry + *(int32_t *)entry))(argc, argv);
  return YES;
}

NSBundle *SRWidgetExtension(void) {
  NSURL *plugIns = NSBundle.mainBundle.builtInPlugInsURL;
  for (NSURL *url in plugIns ? [NSFileManager.defaultManager contentsOfDirectoryAtURL:plugIns includingPropertiesForKeys:nil options:0 error:NULL] : @[]) {
    NSBundle *bundle = [NSBundle bundleWithURL:url];
    if ([[bundle objectForInfoDictionaryKey:@"NSExtension"][@"NSExtensionPointIdentifier"] isEqual:@"com.apple.widgetkit-extension"]) {
      return bundle;
    }
  }
  return nil;
}

// An extension has a data container of its own, next to the app's; what it shares with the app is in an app group.
NSString *SRExtensionHome(NSBundle *extension) {
  NSString *home = [NSHomeDirectory() stringByAppendingPathComponent:[@"Library/SkyRoom/Extensions" stringByAppendingPathComponent:extension.bundleIdentifier]];
  for (NSString *dir in @[ @"tmp", @"Documents", @"Library/Caches", @"SystemData" ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:[home stringByAppendingPathComponent:dir] withIntermediateDirectories:YES attributes:nil error:NULL];
  }
  return home;
}
static NSArray<NSString *> *SRExtensionEnvironment(NSBundle *extension) {
  NSString *home = SRExtensionHome(extension);
  return @[ [@"HOME=" stringByAppendingString:home], [@"CFFIXED_USER_HOME=" stringByAppendingString:home], [NSString stringWithFormat:@"TMPDIR=%@/tmp/", home],
            [@"XPC_SERVICE_NAME=" stringByAppendingString:extension.bundleIdentifier] ];
}
static NSArray<NSString *> *SRExtensionClock(void) {
  double (*now)(void) = dlsym(RTLD_DEFAULT, "SRClockNow");
  if (!now || (!getenv("CLOCK_RATE") && !getenv("CLOCK_DATE"))) {
    return nil;
  }
  return @[ [NSString stringWithFormat:@"CLOCK_DATE=%.6f", now()], @"CLOCK_RATE=1" ];   // on a manual one it would wait forever
}

// each family's size, corners and content margins in points on a screen this wide (Human Interface Guidelines, Widgets)
static NSArray<NSDictionary *> *SRWidgetFamilies(CGFloat width) {
  static const struct {
    CGFloat screen, small, medium, large, extraLarge;   // extraLarge: only on an iPad
  } kSizes[] = { { 1024, 170, 378.5, 378.5, 795 }, { 820, 155, 342, 342, 715.5 }, { 810, 146, 320.5, 320.5, 669 }, { 744, 141, 305.5, 305.5, 634.5 },
                 { 430, 170, 364, 382 }, { 414, 169, 360, 379 }, { 390, 158, 338, 354 }, { 375, 155, 329, 345 }, { 0, 141, 292, 311 } };
  size_t i = 0;
  while (width < kSizes[i].screen) {
    i++;
  }
  CGFloat small = kSizes[i].small, medium = kSizes[i].medium, large = kSizes[i].large;
  NSArray *extraLarge = kSizes[i].extraLarge ? @[ @{ @"name": @"extraLarge", @"width": @(kSizes[i].extraLarge), @"height": @(large), @"radius": @22, @"margin": @16 } ] : @[];
  return [@[
    @{ @"name": @"small", @"width": @(small), @"height": @(small), @"radius": @22, @"margin": @16 },
    @{ @"name": @"medium", @"width": @(medium), @"height": @(small), @"radius": @22, @"margin": @16 },
    @{ @"name": @"large", @"width": @(medium), @"height": @(large), @"radius": @22, @"margin": @16 },
    @{ @"name": @"circular", @"width": @72, @"height": @72, @"radius": @36, @"margin": @0 },
    @{ @"name": @"rectangular", @"width": @160, @"height": @72, @"radius": @0, @"margin": @0 },
    @{ @"name": @"inline", @"width": @234, @"height": @26, @"radius": @0, @"margin": @0 },
  ] arrayByAddingObjectsFromArray:extraLarge];
}

// The request for the extension, or nil and what is wrong with the arguments.
static NSDictionary *SRWidgetRequest(NSDictionary *args, NSString **error) {
  NSMutableDictionary *request = [NSMutableDictionary dictionary];
  request[@"kind"] = args[@"kind"];
  NSString *directory = args[@"directory"];
  if (!directory) {
    return request;
  }
  NSArray *families = SRWidgetFamilies(MIN(UIScreen.mainScreen.bounds.size.width, UIScreen.mainScreen.bounds.size.height));
  if (args[@"family"]) {
    NSArray *chosen = [families filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name == %@", args[@"family"]]];
    if (!chosen.count) {
      *error = [NSString stringWithFormat:@"There is no family %@ (%@)", args[@"family"], [[families valueForKey:@"name"] componentsJoinedByString:@", "]];
      return nil;
    }
    families = chosen;
  }
  [request addEntriesFromDictionary:@{ @"families": families, @"directory": directory, @"scale": @(UIScreen.mainScreen.scale),
                                       @"dark": SRScenesScreen().traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark ? @YES : @NO }];
  request[@"dark"] = args[@"dark"] ?: request[@"dark"];
  request[@"limit"] = args[@"limit"];
  return request;
}

enum { kTimelineSeconds = 50 };   // less than `skyroom widgets` waits

static void SRAskWidgets(NSDictionary *args, SRSystemReply reply) {
  NSBundle *extension = SRWidgetExtension();
  if (!extension) {
    reply(nil, @"The app has no widget extension");
    return;
  }
  NSString *error = nil;
  NSDictionary *request = SRWidgetRequest(args, &error);
  if (!request) {
    reply(nil, error);
    return;
  }
  NSData *json = [NSJSONSerialization dataWithJSONObject:request options:0 error:NULL];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSArray *clock = SRExtensionClock();
    SRHelper h = { .path = extension.executablePath.fileSystemRepresentation, .role = SRRoleExtension,
                   .insert = clock ? "determinism.dylib:xpcservices.dylib:app.dylib:widgets.dylib" : "xpcservices.dylib:app.dylib:widgets.dylib",
                   .environment = [SRExtensionEnvironment(extension) arrayByAddingObjectsFromArray:clock ?: @[]], .inNamespace = YES, .timeoutSeconds = 30, .tag = "widgets" };
    mach_port_t listener = MACH_PORT_NULL;
    pid_t pid = SRSpawnHelper(&h, &listener);
    if (pid < 0) {
      reply(nil, [NSString stringWithFormat:@"%@ didn't start, the app's log may say why", extension.bundlePath.lastPathComponent]);
      return;
    }
    xpc_connection_t c = sr_xpc_create_from_endpoint(xpc_endpoint_create_mach_port_4sim(listener));
    xpc_connection_set_event_handler(c, ^(xpc_object_t event) {});
    xpc_connection_activate(c);
    xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_data(message, "request", json.bytes, json.length);
    __block xpc_object_t answer = nil;
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    xpc_connection_send_message_with_reply(c, message, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(xpc_object_t got) {
      answer = got;
      dispatch_semaphore_signal(answered);
    });
    if (dispatch_semaphore_wait(answered, dispatch_time(DISPATCH_TIME_NOW, kTimelineSeconds * NSEC_PER_SEC))) {
      kill(pid, SIGKILL);   // our child; the handler then gets an error
      waitpid(pid, NULL, 0);
      xpc_connection_cancel(c);
      reply(nil, [NSString stringWithFormat:@"The widget extension gave no timeline in %d s", kTimelineSeconds]);
      return;
    }
    size_t size = 0;
    const void *bytes = xpc_get_type(answer) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_data(answer, "answer", &size) : NULL;
    const char *problem = xpc_get_type(answer) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_string(answer, "error") : NULL;
    id value = bytes ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:size] options:0 error:NULL] : nil;
    xpc_connection_cancel(c);
    if (!bytes && !problem) {
      sleep(1);   // it is crashing: for its own status
    }
    kill(pid, SIGKILL);   // our child, done
    int status = 0;
    waitpid(pid, &status, 0);
    NSString *how = WIFSIGNALED(status) ? [NSString stringWithFormat:@"(%s)", strsignal(WTERMSIG(status))] : [NSString stringWithFormat:@"with %d", WEXITSTATUS(status)];
    reply(value, value ? nil : problem ? @(problem) : [@"The widget extension exited " stringByAppendingString:how]);
  });
}

// What WidgetCenter asks chronod, which only runs beside SpringBoard. Without it no widget is shown, and there is nothing to reload.
@interface SRWidgetCenter : NSObject
@property (readonly) NSXPCConnection *chronod;   // nil: it doesn't run
@end
static NSString *const kWidgetCenter = @"com.apple.chrono.widgetcenterconnection";
static NSXPCInterface *SRWidgetCenterInterface(void) {
  NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:objc_getProtocol("WidgetKit.WidgetCenterConnection_Host")];
  [interface setClasses:[NSSet setWithObjects:NSArray.class, NSClassFromString(@"CHSWidget"), nil] forSelector:@selector(_loadCurrentConfigurations:) argumentIndex:0 ofReply:YES];
  return interface;
}
@implementation SRWidgetCenter {
  pid_t _springBoard;   // whose chronod it is
}
@synthesize chronod = _chronod;
- (NSXPCConnection *)chronod {
  @synchronized(self) {
    pid_t springBoard = SRWidgetExtension() ? SRSpringBoardPID() : 0;
    if (springBoard != _springBoard) {
      [_chronod invalidate];
      _chronod = springBoard ? SRServiceConnection(kWidgetCenter) : nil;
      _chronod.remoteObjectInterface = SRWidgetCenterInterface();
      [_chronod resume];
      _springBoard = springBoard;
    }
    return _chronod;
  }
}
- (void)dealloc {
  [_chronod invalidate];
}
- (void)_loadCurrentConfigurations:(void (^)(NSArray *configurations, NSError *error))reply {
  NSXPCConnection *chronod = self.chronod;
  if (!chronod) {
    reply(@[], nil);
    return;
  }
  [[chronod remoteObjectProxyWithErrorHandler:^(NSError *e) {
    reply(nil, e);
  }] _loadCurrentConfigurations:reply];
}
// The others want something reloaded, or a token. Each ends with a block that takes an error and up to two objects.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
  const char *types = protocol_getMethodDescription(objc_getProtocol("WidgetKit.WidgetCenterConnection_Host"), sel, YES, YES).types;
  return types ? [NSMethodSignature signatureWithObjCTypes:types] : [super methodSignatureForSelector:sel];
}
- (void)forwardInvocation:(NSInvocation *)call {
  __unsafe_unretained void (^last)(id, id, id);
  [call getArgument:&last atIndex:call.methodSignature.numberOfArguments - 1];
  void (^reply)(id, id, id) = last;
  NSXPCConnection *chronod = self.chronod;
  if (chronod) {
    [call invokeWithTarget:[chronod remoteObjectProxyWithErrorHandler:^(NSError *e) {
      reply(nil, nil, nil);
    }]];
  } else {
    reply(nil, nil, nil);
  }
}
@end

void SRWidgetsStart(void) {
  SRStandInFor(kWidgetCenter, ^(NSXPCConnection *connection) {
    connection.exportedInterface = SRWidgetCenterInterface();
    connection.exportedObject = [SRWidgetCenter new];
  });
  SRSystemOn(@"widgets", ^(NSDictionary *args, SRSystemReply reply) {
    SRAskWidgets(args, reply);
  });
}
