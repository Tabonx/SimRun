// system.m — what iOS does to an app, as commands: openurl, background, foreground, lock, memory-warning, app-state
// (docs/system.md).
#import "client.h"

// The operation's outcome: its value ({} if it has none), or an error reply.
NSDictionary *System(NSString *name, NSString *app, NSDictionary *args, NSDictionary *options) {
  double timeout = options[@"timeout"] ? [options[@"timeout"] doubleValue] : 60;
  NSMutableDictionary *req = [@{ @"action": @"system", @"instance": app, @"name": name, @"args": args, @"timeout": @(timeout) } mutableCopy];
  req[@"profile"] = options[@"profile"];
  NSDictionary *reply = Ask(req, NO, timeout + 60, nil, nil);
  if (reply[@"exception"]) {   // "Error: what is wrong", then where in SimRun's own script
    NSString *text = [reply[@"exception"] componentsSeparatedByString:@"\n"].firstObject;
    return Error([reply[@"code"] isEqual:@"timeout"] ? @"timeout" : @"failed", @"%@", [text hasPrefix:@"Error: "] ? [text substringFromIndex:7] : text);
  }
  if (!reply[@"result"]) {
    return reply;
  }
  id value = [NSJSONSerialization JSONObjectWithData:[reply[@"result"] dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
  return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static NSDictionary *Options(NSDictionary *more) {
  NSMutableDictionary *names = [@{ @"-p": @"profile", @"--profile": @"profile", @"--timeout": @"timeout" } mutableCopy];
  [names addEntriesFromDictionary:more ?: @{}];
  return names;
}

// Prints what an operation without a value did.
static int Done(NSDictionary *reply, NSString *what) {
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(reply[@"pid"] ? AppJSON(reply) : @{ what: @YES });
  } else if (reply[@"pid"]) {
    Print([NSString stringWithFormat:@"%@ was launched for it: pid %@", reply[@"title"], reply[@"pid"]]);
  }
  return kOK;
}

int OpenURL(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 2, 2, o, rest)) {
    return kUsage;
  }
  return Done(System(@"openurl", rest[0], @{ @"url": rest[1] }, o), @"opened");
}

static int Move(NSArray<NSString *> *args, NSString *operation, NSString *done) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 1, 1, o, rest)) {
    return kUsage;
  }
  return Done(System(operation, rest[0], @{}, o), done);
}
int Background(NSArray<NSString *> *args) {
  return Move(args, @"background", @"background");
}
int Foreground(NSArray<NSString *> *args) {   // also `unlock`
  return Move(args, @"foreground", @"foreground");
}
int Lock(NSArray<NSString *> *args) {
  return Move(args, @"lock", @"locked");
}
int MemoryWarning(NSArray<NSString *> *args) {
  return Move(args, @"memory-warning", @"warned");
}
