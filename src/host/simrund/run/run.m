// run.m — see run.h.
#import "run.h"
#import "interface/interface.h"
#import "running/running.h"
#include "simrund_proto.h"

static const NSTimeInterval kPatience = 24 * 3600;   // a first launch can take minutes, and a person can quit it
static const NSTimeInterval kDataPatience = 300;

NSString *SROwnSocket(void) {
  char path[1024];
  simrund_socket_path(path, sizeof path);
  return @(path);
}
static void Ask(NSString *socket, NSDictionary *request, NSTimeInterval timeout, void (^done)(NSDictionary *)) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary *reply = SRAskServer(socket, request, timeout);
    dispatch_async(dispatch_get_main_queue(), ^{
      done(reply);
    });
  });
}
static void WakeOwn(void (^done)(NSString *problem)) {
  SRSimrun(@[ @"runtimes" ], done);
}
void SRAskOwn(NSDictionary *request, void (^done)(NSDictionary *)) {
  WakeOwn(^(NSString *problem) {
    if (problem) {
      done(@{ @"error": problem });
    } else {
      Ask(SROwnSocket(), request, kDataPatience, done);
    }
  });
}

@implementation SRRun
+ (instancetype)runOf:(SRBuild *)build {
  SRRun *run = [SRRun new];
  run.build = build;
  return run;
}
static void YieldFocus(void) {
  if (@available(macOS 14.0, *)) {
    [NSApp yieldActivationToApplicationWithBundleIdentifier:[SRAppID() stringByAppendingString:@".server"]];
  }
}
- (void)start {
  SRInterface.shared.busy++;
  if (!SREnvironment.runtimeRoot) {
    [SRInterface.shared sayNoRuntime];
    [self end];
    return;
  }
  YieldFocus();
  _options = _options ?: [SRRunOptions optionsFor:_build.identifier profile:_profile];
  if (_socket) {
    [self giveData];
    return;
  }
  _socket = SROwnSocket();
  WakeOwn(^(NSString *problem) {
    if (problem) {
      [self failed:@{ @"error": problem }];
    } else {
      [self giveData];
    }
  });
}
- (void)end {
  SRInterface.shared.busy--;
  [SRInterface.shared settle];
}
- (void)giveData {
  if (!_empty && !_state) {
    [self run];
    return;
  }
  NSMutableDictionary *request = [@{ @"action": @"state", @"do": _empty ? @"empty" : @"restore", @"app": _build.path, @"profile": _profile ?: @"default" } mutableCopy];
  request[@"name"] = _state;
  Ask(_socket, request, kDataPatience, ^(NSDictionary *reply) {
    if (reply[@"error"]) {
      [self failed:reply];
    } else {
      [self run];
    }
  });
}
- (void)run {
  NSMutableDictionary *variables = [_options.variables mutableCopy];
  [variables addEntriesFromDictionary:_options.lines];
  NSMutableDictionary *request = [@{ @"action": @"run", @"detach": @YES, @"argv": [@[ _build.path ] arrayByAddingObjectsFromArray:_options.words],
                                     @"env": SREnvironment.processEnvironment, @"variables": variables, @"withWatchApp": @(_options.watchApp),
                                     @"owner": SR_OWN, @"timeout": @(kPatience) } mutableCopy];
  request[@"profile"] = _profile;
  request[@"runtime"] = _options.runtime;
  request[@"device"] = _options.device;
  request[@"insert"] = NSProcessInfo.processInfo.environment[@"SIMAPP_EXTRA_INSERT"];
  request[@"replaces"] = _replaces;
  Ask(_socket, request, kPatience, ^(NSDictionary *reply) {
    NSString *code = reply[@"code"];
    if ([code isEqual:@"already_running"]) {
      [self findTheOther:reply];
    } else if ([code isEqual:@"app_exited"]) {
      [self open:reply[@"launchID"] else:[reply[@"exit"][@"reason"] hasPrefix:@"was quit"] ? nil : reply];
    } else if (code && !(self->_replaces && [code isEqual:@"launch_failed"])) {   // the window it was to have says that
      [self failed:reply];
    } else {
      [self end];
    }
  });
}
- (void)findTheOther:(NSDictionary *)error {
  Ask(_socket, @{ @"action": @"list" }, 5, ^(NSDictionary *reply) {
    for (NSDictionary *other in reply[@"instances"]) {
      if ([other[@"app"] isEqual:self->_build.path] && [other[@"profile"] ?: @"default" isEqual:self->_profile ?: @"default"]) {
        [self open:other[@"launchID"] else:error];
        return;
      }
    }
    [SRInterface.shared runWith:self];
    [self end];
  });
}
- (void)open:(NSString *)launchID {
  SRInterface.shared.busy++;
  _socket = _socket ?: SROwnSocket();
  YieldFocus();
  [self open:launchID else:@{ @"error": @"The run has ended." }];
}
// Its window says more than an alert, also the one that a crash has left.
- (void)open:(NSString *)launchID else:(NSDictionary *)error {
  Ask(_socket, @{ @"action": @"front", @"instance": launchID ?: @"", @"owner": SR_OWN }, 5, ^(NSDictionary *reply) {
    if (reply[@"error"] && error) {
      [self failed:error];
    } else {
      [self end];
    }
  });
}
- (void)failed:(NSDictionary *)error {
  NSAlert *alert = SRAlert([NSString stringWithFormat:@"%@ can’t run", _build.name], error[@"error"]);
  [alert addButtonWithTitle:@"OK"];
  if (!_replaces) {
    [alert addButtonWithTitle:@"Run With…"];
  }
  [NSApp activate];
  if ([alert runModal] == NSAlertSecondButtonReturn) {
    [SRInterface.shared runWith:self];
  }
  [self end];
}
@end
