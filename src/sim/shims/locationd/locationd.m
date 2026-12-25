// locationd.dylib — loaded into the runtime's own locationd (simns inserts it: SIMNS_DAEMON_INSERT). It answers what
// locationd would ask the parts of iOS that SimRun doesn't run (docs/system.md):
//
//   * LaunchServices: the record of an app, from its bundle, whose path the app leaves in Library/SimRun/Apps
//     (app/system/installed.m).
//   * runningboardd: whether an app runs and is in front, from the notifyd state that the app posts.
//   * SpringBoard: the question whether an app may use the location goes to the app (app/system/location.m). The status
//     bar's arrow is nobody's business: without its server, publishing it calls itself until the stack ends.
//   * the home directory, which would be /var/root's.
//   * the entitlements of Settings, which `simrun privacy` needs in the app's own process.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <notify.h>
#include <signal.h>

@interface NSObject (SRRunningBoard)
+ (instancetype)stateWithProcess:(id)process;
+ (instancetype)updateWithState:(id)state previousState:(id)previous exitEvent:(id)event;
+ (instancetype)monitor;
- (void)updateConfiguration:(void (^)(id))configure;
- (id)configuration;
- (void (^)(id, id, id))updateHandler;
- (void)setTaskState:(uint8_t)state;
- (void)setEndowmentNamespaces:(NSSet *)namespaces;
@end

#define LOG(fmt, ...) fprintf(stderr, "[locationd.dylib] " fmt "\n", ##__VA_ARGS__)

extern CFURLRef CFCopyHomeDirectoryURLForUser(CFStringRef user);
static CFURLRef home(CFStringRef user) {
  return (CFURLRef)CFBridgingRetain([NSURL fileURLWithPath:@(getenv("HOME")) isDirectory:YES]);
}
// ---------------------------------------------------------------- asking the user
// locationd has SpringBoard show a CFUserNotification. The app has one of its own, so it gets the question as a file and is
// told by notifyd, whose state brings the answer back: the default button (0), the alternate (1) or the other one (2).
// locationd asks nothing else until then, so when the app ends first, it gets the question again at its next start. An app
// that didn't run is allowed.
typedef void (*Callback)(CFTypeRef question, CFOptionFlags response);
extern CFTypeRef UserNotificationCreate(CFAllocatorRef a, CFTimeInterval timeout, CFOptionFlags flags, SInt32 *error, CFDictionaryRef d) __asm__("_CFUserNotificationCreate");
extern CFRunLoopSourceRef UserNotificationCreateRunLoopSource(CFAllocatorRef a, CFTypeRef question, Callback callback, CFIndex order) __asm__("_CFUserNotificationCreateRunLoopSource");
extern SInt32 UserNotificationCancel(CFTypeRef question) __asm__("_CFUserNotificationCancel");

static NSMutableDictionary<NSString *, id> *gUpdates;   // the last one of each app
static NSMutableDictionary<NSString *, dispatch_block_t> *gUnanswered;   // by the app that ended
static dispatch_queue_t gQueue;

@interface SRQuestion : NSObject
@property NSDictionary *text;
@property Callback callback;
@end
@implementation SRQuestion
- (void)askThen:(void (^)(CFOptionFlags response))done {
  NSString *identifier = [self.text[@"SBUserNotificationAllowedApplications"] firstObject];
  pid_t pid = [[gUpdates[identifier ?: @""] valueForKeyPath:@"state.process.pid"] intValue];
  if (!pid || kill(pid, 0)) {
    LOG("allowed: %s", [self.text[@"AlertHeader"] UTF8String]);
    done(2);
    return;
  }
  NSString *name = [NSString stringWithFormat:@"dev.simrun.location.%d", pid];
  int token;
  dispatch_source_t exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, gQueue);
  notify_register_dispatch([name stringByAppendingString:@".answer"].UTF8String, &token, gQueue, ^(int token) {
    uint64_t response = 0;
    notify_get_state(token, &response);
    notify_cancel(token);
    dispatch_source_cancel(exit);
    done(response);
  });
  dispatch_source_set_event_handler(exit, ^{
    notify_cancel(token);
    dispatch_source_cancel(exit);
    gUnanswered[identifier] = ^{
      [self askThen:done];
    };
  });
  dispatch_resume(exit);
  [self.text writeToFile:[@(getenv("HOME")) stringByAppendingPathComponent:[@"Library/SimRun" stringByAppendingPathComponent:name]] atomically:YES];
  notify_post(name.UTF8String);
}
@end
static void nothing(void *question) {
}
static void scheduled(void *question, CFRunLoopRef loop, CFRunLoopMode mode) {
  SRQuestion *q = (__bridge SRQuestion *)question;
  id where = CFBridgingRelease(CFRetain(loop)), when = [(__bridge NSString *)mode copy];
  dispatch_async(gQueue, ^{
    [q askThen:^(CFOptionFlags response) {
      CFRunLoopPerformBlock((__bridge CFRunLoopRef)where, (__bridge CFTypeRef)when, ^{
        q.callback((__bridge CFTypeRef)q, response);
      });
      CFRunLoopWakeUp((__bridge CFRunLoopRef)where);
    }];
  });
}

static CFTypeRef create(CFAllocatorRef a, CFTimeInterval timeout, CFOptionFlags flags, SInt32 *error, CFDictionaryRef d) {
  SRQuestion *question = [SRQuestion new];
  question.text = [(__bridge NSDictionary *)d copy];
  if (error) {
    *error = 0;
  }
  return CFBridgingRetain(question);
}
static CFRunLoopSourceRef createSource(CFAllocatorRef a, CFTypeRef question, Callback callback, CFIndex order) {
  ((__bridge SRQuestion *)question).callback = callback;
  CFRunLoopSourceContext context = { .info = (void *)question, .retain = CFRetain, .release = CFRelease, .schedule = scheduled, .perform = nothing };
  return CFRunLoopSourceCreate(a, order, &context);
}
static SInt32 cancel(CFTypeRef question) {
  return 0;
}
__attribute__((used, section("__DATA,__interpose"))) static struct { const void *new, *old; } interposers[] = {
  { home, CFCopyHomeDirectoryURLForUser },
  { create, UserNotificationCreate },
  { createSource, UserNotificationCreateRunLoopSource },
  { cancel, UserNotificationCancel },
};

static void Swizzle(Class class, const char *sel, id block) {
  Method m = class_getInstanceMethod(class, sel_registerName(sel));
  if (!m) {
    LOG("%s has no %s", class_getName(class), sel);
    return;
  }
  method_setImplementation(m, imp_implementationWithBlock(block));
}

static NSBundle *App(NSString *identifier);

// ---------------------------------------------------------------- whether an app is in use
// What runningboardd would tell: the app posts its state (location.m) as pid << 1 | foreground.
@interface SRProcess : NSObject   // stands in for an RBSProcessHandle and its RBSProcessBundle
@property pid_t pid;
@property NSString *identifier;
@end
@implementation SRProcess
- (id)bundle {
  return self;
}
- (id)lastExitContext {
  return nil;
}
- (NSString *)path {
  return App(self.identifier).bundlePath;
}
- (id)forwardingTargetForSelector:(SEL)sel {   // logged before it throws: a gap
  LOG("process: asked for %s", sel_getName(sel));
  return nil;
}
@end

static NSMutableArray *gMonitors;

static void Notify(id monitor, id update) {
  void (^handler)(id, id, id) = [[monitor configuration] updateHandler];
  if (handler) {
    handler(monitor, [update valueForKeyPath:@"state.process"], update);
  }
}
static void Tell(NSString *identifier, pid_t pid, BOOL running, BOOL foreground) {
  SRProcess *process = [SRProcess new];
  process.pid = pid;
  process.identifier = identifier;
  id state = [objc_getClass("RBSProcessState") stateWithProcess:process];
  [state setTaskState:running ? 4 : 1];
  [state setEndowmentNamespaces:foreground ? [NSSet setWithObject:@"com.apple.frontboard.visibility"] : [NSSet set]];
  id update = [objc_getClass("RBSProcessStateUpdate") updateWithState:state previousState:[gUpdates[identifier] valueForKey:@"state"] exitEvent:nil];
  gUpdates[identifier] = update;
  for (id monitor in gMonitors) {
    Notify(monitor, update);
  }
  dispatch_block_t ask = running ? gUnanswered[identifier] : nil;
  if (ask) {
    gUnanswered[identifier] = nil;
    ask();
  }
}
static void Watch(NSString *identifier) {
  static NSMutableDictionary *watched;
  if (!watched) {
    watched = [NSMutableDictionary dictionary];
  }
  if (watched[identifier]) {
    return;
  }
  int token = 0;
  __block dispatch_source_t exit;
  void (^changed)(int) = ^(int token) {
    uint64_t state = 0;
    notify_get_state(token, &state);
    pid_t pid = (pid_t)(state >> 1);
    if (!pid || kill(pid, 0)) {
      return;
    }
    if (exit) {
      dispatch_source_cancel(exit);
    }
    exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, gQueue);
    dispatch_source_set_event_handler(exit, ^{
      Tell(identifier, pid, NO, NO);
    });
    dispatch_resume(exit);
    Tell(identifier, pid, YES, state & 1);
  };
  notify_register_dispatch([@"dev.simrun.app." stringByAppendingString:identifier].UTF8String, &token, gQueue, changed);
  watched[identifier] = @(token);
  changed(token);
}

// ---------------------------------------------------------------- the apps
static NSBundle *App(NSString *identifier) {
  NSString *file = [@(getenv("HOME")) stringByAppendingPathComponent:[@"Library/SimRun/Apps" stringByAppendingPathComponent:identifier]];
  NSString *path = [NSDictionary dictionaryWithContentsOfFile:file][@"path"];
  NSBundle *bundle = path ? [NSBundle bundleWithPath:path] : nil;
  if (bundle) {
    dispatch_async(gQueue, ^{
      Watch(identifier);
    });
  }
  return bundle;
}

@interface SRAppRecord : NSObject
@property NSBundle *bundle;
@end
@implementation SRAppRecord
- (NSString *)bundleIdentifier {
  return self.bundle.bundleIdentifier;
}
- (NSURL *)URL {
  return self.bundle.bundleURL;
}
- (NSURL *)executableURL {
  return self.bundle.executableURL;
}
- (NSString *)localizedName {
  return [self.bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [self.bundle objectForInfoDictionaryKey:@"CFBundleName"] ?: self.bundleIdentifier;
}
- (NSString *)localizedNameWithPreferredLocalizations:(NSArray *)localizations {
  return self.localizedName;
}
- (id)appClipMetadata {
  return nil;
}
- (NSSet *)applicationExtensionRecords {
  return [NSSet set];
}
- (id)forwardingTargetForSelector:(SEL)sel {
  LOG("asked for %s", sel_getName(sel));
  return nil;
}
@end

__attribute__((constructor)) static void Init(void) {
  gQueue = dispatch_queue_create("dev.simrun.locationd", DISPATCH_QUEUE_SERIAL);
  gMonitors = [NSMutableArray array];
  gUpdates = [NSMutableDictionary dictionary];
  gUnanswered = [NSMutableDictionary dictionary];
  Swizzle(object_getClass(objc_getClass("RBSProcessMonitor")), "monitorWithConfiguration:", ^id(id class, void (^configure)(id monitor)) {
    id monitor = [class monitor];
    [monitor updateConfiguration:configure];
    dispatch_async(gQueue, ^{
      [gMonitors addObject:monitor];
      for (id update in gUpdates.allValues) {
        Notify(monitor, update);
      }
    });
    return monitor;
  });
  // what Settings may do, and `simrun privacy` does from the app itself (location.m)
  Method entitlement = class_getInstanceMethod(NSXPCConnection.class, sel_registerName("valueForEntitlement:"));
  IMP original = method_getImplementation(entitlement);
  Swizzle(NSXPCConnection.class, "valueForEntitlement:", ^id(id connection, NSString *name) {
    return [@[ @"com.apple.locationd.authorizeapplications", @"com.apple.locationd.effective_bundle" ] containsObject:name]
        ? @YES : ((id (*)(id, SEL, id))original)(connection, sel_registerName("valueForEntitlement:"), name);
  });
  Swizzle(objc_getClass("LSApplicationWorkspace"), "applicationIsInstalled:", ^BOOL(id workspace, NSString *identifier) {
    return App(identifier) != nil;
  });
  Swizzle(object_getClass(objc_getClass("STStatusDomainPublisherXPCServerHandle")), "sharedMachServiceServerHandle", ^id(id class) {
    return nil;
  });
  // an init: takes the caller's reference to self, and gives one to what it returns
  Swizzle(objc_getClass("LSApplicationRecord"), "initWithBundleIdentifier:allowPlaceholder:error:",
    ^const void *(__unsafe_unretained id self, NSString *identifier, BOOL placeholder, NSError **error) {
      CFBridgingRelease((__bridge const void *)self);
      SRAppRecord *record = [SRAppRecord new];
      record.bundle = App(identifier);
      return record.bundle ? CFBridgingRetain(record) : NULL;
    });
}
