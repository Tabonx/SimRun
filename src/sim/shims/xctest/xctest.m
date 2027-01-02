// xctest.dylib — runs a project's tests without Xcode, testmanagerd or a booted simulator (docs/xctest.md). `skyroom test`
// inserts it into the process the tests run in: the app (with Apple's libXCTestBundleInject.dylib, as Xcode does), the
// platform's xctest tool, or an XCUITest runner app.
//
// XCTest has one way to run tests as Xcode does, reporting everything, XCTest's and Swift Testing's results alike: a
// session with the IDE, over a connection testmanagerd brokers. Both are objects XCTestCore reaches through a proxy, so
// both ends are stood in for here, in the process: nothing is serialized, and an event is on its way to `skyroom test`
// before the test that caused it goes on.
#import "xctest.h"
#import "../../common/hook.h"
#import "spi.h"
#import <objc/runtime.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>

NSDictionary *SRTestPlan(void) {
  static NSDictionary *plan;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const char *path = getenv("SKYROOM_TEST");
    NSData *data = path ? [NSData dataWithContentsOfFile:@(path)] : nil;
    NSMutableDictionary *read = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    // an app that runs as a copy (devicebuild.h) has its tests in the copy
    NSString *own = [NSBundle.mainBundle.builtInPlugInsPath stringByAppendingPathComponent:[read[@"bundle"] lastPathComponent]];
    if (own && [NSFileManager.defaultManager fileExistsAtPath:own]) {
      read[@"bundle"] = own;
    }
    plan = read;
  });
  return plan;
}

void SREmit(NSDictionary *event) {
  static int fd = -1;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    fd = open([SRTestPlan()[@"events"] fileSystemRepresentation], O_WRONLY | O_APPEND | O_CLOEXEC);
  });
  NSMutableDictionary *e = [event mutableCopy];
  e[@"time"] = @(NSDate.date.timeIntervalSince1970);
  NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:e options:NSJSONWritingWithoutEscapingSlashes error:nil] mutableCopy];
  [line appendBytes:"\n" length:1];
  if (write(fd, line.bytes, line.length) < 0) {
    _exit(70);   // skyroom test is gone
  }
}

static int gOutput;
NSNumber *SRPrinted(void) {
  struct stat output;
  return fstat(gOutput, &output) ? @0 : @(output.st_size);
}

Method SRNeedMethod(Class cls, SEL sel, const char *types) {
  Method m = SRMethod(cls, sel, types);
  if (!m) {
    SREmit(@{ @"event": @"error", @"message": [NSString stringWithFormat:@"this Xcode's XCTest has no [%s %s]", class_getName(cls), sel_getName(sel)] });
    _exit(70);
  }
  return m;
}
void SRReplaceMethod(Class cls, SEL sel, id block) {
  method_setImplementation(SRNeedMethod(cls, sel, SRBlockTypes(block)), imp_implementationWithBlock(block));
}

id SRCapabilities(void) {
  static id capabilities;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    Class c = objc_allocateClassPair(NSClassFromString(@"XCTCapabilities"), "SRCapabilities", 0);
    class_addMethod(c, @selector(hasCapability:), imp_implementationWithBlock(^BOOL(id self, NSString *name) {
                      return YES;
                    }), "B@:@");
    class_addMethod(c, @selector(versionForCapability:), imp_implementationWithBlock(^NSUInteger(id self, NSString *name) {
                      return 100;
                    }), "Q@:@");
    objc_registerClassPair(c);
    capabilities = [[c alloc] initWithDictionary:@{}];
  });
  return capabilities;
}

// The session XCTestCore reports to: its own class, on a socket nobody reads, with our object as the IDE's proxy.
static id MakeIDESession(id delegate) {
  int fds[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, fds)) {
    return nil;
  }
  id transport = [[NSClassFromString(@"DTXSocketTransport") alloc] initWithConnectedSocket:fds[0] disconnectAction:^{}];
  id session = [[NSClassFromString(@"XCTRunnerIDESession") alloc] initWithTransport:transport delegate:delegate];
  object_setIvar(session, class_getInstanceVariable([session class], "_IDEProxy"), SRIDEProxy());
  CFRetain((__bridge CFTypeRef)SRIDEProxy());   // the ivar's reference
  SRIDESessionStarted(session);
  return session;
}

// waitForExistence and every other expectation of a predicate look once a second, first after a second. That is most of their time if what
// they wait for is there by then. So they look ten times as often, but leave the app three times as long to itself as a look has taken, up
// to XCTest's second: it answers on its main thread, and would get nothing else done. On a clock that jumps a wait may cost nothing but
// its looks, so there they also leave as long as they have waited, but look at each full second as XCTest does.
static void LookSooner(BOOL jumps) {
  static const double kInterval = 0.1;
  static const void *kBegan = &kBegan, *kNext = &kNext;
  Class expectation = NSClassFromString(@"XCTNSPredicateExpectation");
  SEL look = @selector(_considerFulfilling), begin = @selector(setHasBeenWaitedOn:wait:);
  Method method = SRMethod(expectation, look, "v@:");
  if (!method) {
    return;
  }
  SRForward(expectation, begin, waitOn, void (*)(id, SEL, BOOL, id), ^(id self, BOOL waitedOn, id wait) {
    objc_setAssociatedObject(self, kBegan, @(NSProcessInfo.processInfo.systemUptime), OBJC_ASSOCIATION_RETAIN);
    waitOn(self, begin, waitedOn, wait);
  });
  void (*original)(id, SEL) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^(id self) {
    double start = NSProcessInfo.processInfo.systemUptime;
    if (start < [objc_getAssociatedObject(self, kNext) doubleValue]) {
      return;
    }
    original(self, look);
    double end = NSProcessInfo.processInfo.systemUptime, next = end + MIN(3 * (end - start), 1);
    if (jumps) {
      double began = [objc_getAssociatedObject(self, kBegan) doubleValue], waited = end - began;
      next = MIN(MAX(next, end + waited), began + floor(waited) + 1 - kInterval / 2);
    }
    objc_setAssociatedObject(self, kNext, @(next), OBJC_ASSOCIATION_RETAIN);
  }));
  [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"XCTNSPredicateExpectationPollingIntervalDefault": @(kInterval) }];
}

__attribute__((constructor)) static void SRXCTestStart(void) {
  if (!SRTestPlan()) {
    return;
  }
  gOutput = fcntl(STDERR_FILENO, F_DUPFD_CLOEXEC, 0);
  unsetenv("SKYROOM_TEST");   // for this process, not for ones it starts
  void (*alwaysSkip)(void) = dlsym(RTLD_DEFAULT, "SRClockAlwaysSkip");
  if (alwaysSkip) {
    alwaysSkip();
  }
  LookSooner(alwaysSkip != NULL);
  SREmit(@{ @"event": @"process", @"pid": @(getpid()) });
  setenv("XCTestSessionIdentifier", NSUUID.UUID.UUIDString.UTF8String, 1);
  setenv("XCTestBundlePath", [SRTestPlan()[@"bundle"] UTF8String], 1);
  Class daemonSession = NSClassFromString(@"XCTRunnerDaemonSession"), ideSession = NSClassFromString(@"XCTRunnerIDESession");
  SRReplaceMethod(object_getClass(daemonSession), @selector(connectionForInitiatingSharedSession), ^id(id self) {
    return SRDaemonConnection();
  });
  SRReplaceMethod(object_getClass(ideSession), @selector(daemonMediatedSessionForSessionIdentifier:daemonSession:delegate:completion:),
                  ^(id self, NSUUID *identifier, id daemon, id delegate, void (^completion)(id, NSError *)) {
    completion(MakeIDESession(delegate), nil);
  });
  // A test that can't go on ends the process, once Xcode has what it reported: skyroom test has it already.
  SRReplaceMethod(ideSession, @selector(flushOutgoingMessagesWithIDEConfirmationTimeout:), ^(id self, double timeout) {});
  if (SRTestPlan()[@"app"]) {
    SRReplaceMethod(daemonSession, @selector(requestAutomationSessionForTestTargetWithPID:preferredBackendPath:reply:),
                    ^(id self, int pid, NSString *path, void (^reply)(id, NSError *)) {
      reply(SRAutomationSessionForPID(pid), nil);
    });
#if TARGET_OS_OSX
    SRCheckXCTest();
#endif
  }
}
