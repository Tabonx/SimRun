// xctest.dylib — runs a project's tests without Xcode, testmanagerd or a booted simulator (docs/xctest.md). `simrun test`
// inserts it into the process the tests run in: the app (with Apple's libXCTestBundleInject.dylib, as Xcode does), the
// platform's xctest tool, or an XCUITest runner app.
//
// XCTest has one way to run tests as Xcode does, reporting everything, XCTest's and Swift Testing's results alike: a
// session with the IDE, over a connection testmanagerd brokers. Both are objects XCTestCore reaches through a proxy, so
// both ends are stood in for here, in the process: nothing is serialized, and an event is on its way to `simrun test`
// before the test that caused it goes on.
#import "xctest.h"
#import "spi.h"
#import <objc/runtime.h>
#include <fcntl.h>
#include <sys/socket.h>

NSDictionary *SRTestPlan(void) {
  static NSDictionary *plan;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const char *path = getenv("SIMRUN_TEST");
    NSData *data = path ? [NSData dataWithContentsOfFile:@(path)] : nil;
    plan = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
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
    _exit(70);   // simrun test is gone
  }
}

void SRReplaceClassMethod(NSString *cls, SEL sel, id block) {
  Method m = class_getClassMethod(NSClassFromString(cls), sel);
  if (!m) {
    SREmit(@{ @"event": @"error", @"message": [NSString stringWithFormat:@"this Xcode's XCTest has no +[%@ %s]", cls, sel_getName(sel)] });
    _exit(70);
  }
  method_setImplementation(m, imp_implementationWithBlock(block));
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

__attribute__((constructor)) static void SRXCTestStart(void) {
  if (!SRTestPlan()) {
    return;
  }
  setvbuf(stdout, NULL, _IOLBF, 0);   // what the tests printed before a crash
  unsetenv("SIMRUN_TEST");   // for this process, not for ones it starts
  SREmit(@{ @"event": @"process", @"pid": @(getpid()) });
  setenv("XCTestSessionIdentifier", NSUUID.UUID.UUIDString.UTF8String, 1);
  setenv("XCTestBundlePath", [SRTestPlan()[@"bundle"] UTF8String], 1);
  SRReplaceClassMethod(@"XCTRunnerDaemonSession", @selector(connectionForInitiatingSharedSession), ^id(id self) {
    return SRDaemonConnection();
  });
  SRReplaceClassMethod(@"XCTRunnerIDESession", @selector(daemonMediatedSessionForSessionIdentifier:daemonSession:delegate:completion:),
                       ^(id self, NSUUID *identifier, id daemonSession, id delegate, void (^completion)(id, NSError *)) {
    completion(MakeIDESession(delegate), nil);
  });
}
