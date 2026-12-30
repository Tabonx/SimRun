// ide.m — Xcode's end of the test session: hands XCTest its configuration, and passes what it reports on to `skyroom test`.
// Its methods return DTXRemoteInvocationReceipts, as the proxy of a remote object does.
#import "xctest.h"
#import "spi.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#include <sys/stat.h>

@interface DTXRemoteInvocationReceipt : NSObject
- (void)handleCompletion:(void (^)(id value, NSError *error))handler;
- (void)invokeCompletionWithReturnValue:(id)value error:(NSError *)error;
@end

static id Receipt(id value) {
  DTXRemoteInvocationReceipt *r = [NSClassFromString(@"DTXRemoteInvocationReceipt") new];
  [r invokeCompletionWithReturnValue:value error:nil];
  return r;
}

static NSString *Identifier(id identifier) {
  return [identifier identifierString] ?: @"";
}

// ---------------------------------------------------------------- the configuration
static id MakeConfiguration(void) {
  NSDictionary *plan = SRTestPlan();
  id c = [NSClassFromString(@"XCTestConfiguration") new];
  [c setTestBundleURL:[NSURL fileURLWithPath:plan[@"bundle"]]];
  [c setProductModuleName:plan[@"module"]];
  [c setReportResultsToIDE:YES];
  [c setTestsDrivenByIDE:YES];
  [c setReportActivities:YES];
  [c setTestsMustRunOnMainThread:YES];
  [c setInProcessParallelizationEnabled:![plan[@"serial"] boolValue]];
  [c setIDECapabilities:SRCapabilities()];
  if (plan[@"app"]) {
    NSMutableDictionary *products = [NSMutableDictionary dictionary];
    for (NSString *path in [plan[@"products"] ?: @[] arrayByAddingObject:plan[@"app"]]) {
      products[[NSBundle bundleWithPath:path].bundleIdentifier ?: @""] = path;
    }
    [c setInitializeForUITesting:YES];
    [c setTargetApplicationPath:plan[@"app"]];
    [c setTargetApplicationBundleID:[NSBundle bundleWithPath:plan[@"app"]].bundleIdentifier];
    [c setTargetApplicationArguments:plan[@"appArguments"] ?: @[]];
    [c setTargetApplicationEnvironment:plan[@"appEnvironment"] ?: @{}];
    [c setTestApplicationDependencies:products];
    [c setSystemAttachmentLifetime:2];   // never: no recording of every test
    [c setAutomationFrameworkPath:[plan[@"automationSupport"] stringByDeletingLastPathComponent]];
  }
  return c;
}

// Whether `names` has the test or a suite it is in. Swift's tests are called Suite/test(), which people type without ().
static BOOL Names(NSArray<NSString *> *names, NSString *test) {
  for (NSString *name in names) {
    if ([test isEqualToString:name] || [test isEqualToString:[name stringByAppendingString:@"()"]] || [test hasPrefix:[name stringByAppendingString:@"/"]]) {
      return YES;
    }
  }
  return NO;
}

// Of all tests, the ones this process runs: its share of the suites, the largest given out first, each to the process
// with the fewest tests so far. A suite with more tests than a process's share is divided. Every process of the target
// comes to the same division.
static NSArray *Selected(NSArray *all) {
  NSDictionary *plan = SRTestPlan();
  NSArray *only = plan[@"only"], *skip = plan[@"skip"];
  NSUInteger shard = [plan[@"shard"] unsignedIntegerValue], shards = [plan[@"shards"] unsignedIntegerValue] ?: 1;
  NSMutableDictionary<NSString *, NSMutableArray *> *suites = [NSMutableDictionary dictionary];
  NSUInteger count = 0;
  for (id test in all) {
    if ([test isContainer] || (only && !Names(only, Identifier(test)))) {
      continue;
    }
    NSString *suite = ((NSArray *)[test components]).firstObject;
    suites[suite] = suites[suite] ?: [NSMutableArray array];
    [suites[suite] addObject:test];
    count++;
  }
  NSUInteger most = (count + shards - 1) / shards;
  NSMutableArray<NSArray *> *parts = [NSMutableArray array];
  for (NSString *name in [suites.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    NSArray *tests = suites[name];
    for (NSUInteger at = 0; at < tests.count; at += most) {
      [parts addObject:[tests subarrayWithRange:NSMakeRange(at, MIN(most, tests.count - at))]];
    }
  }
  [parts sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
    return [@(b.count) compare:@(a.count)];
  }];
  NSMutableArray<NSMutableArray *> *shares = [NSMutableArray array];
  for (NSUInteger i = 0; i < shards; i++) {
    [shares addObject:[NSMutableArray array]];
  }
  for (NSArray *part in parts) {
    NSMutableArray *least = shares[0];
    for (NSMutableArray *share in shares) {
      if (share.count < least.count) {
        least = share;
      }
    }
    [least addObjectsFromArray:part];
  }
  NSMutableArray *mine = [NSMutableArray array];
  for (id test in shares[shard]) {
    if (!Names(skip, Identifier(test))) {
      [mine addObject:test];
    }
  }
  return mine;
}

// ---------------------------------------------------------------- reports
@interface SRIDE : NSObject
@end

@implementation SRIDE {
  id _session;
  NSMutableDictionary<NSNumber *, id> *_launches;   // their progress, by token
  NSMutableDictionary<NSNumber *, NSString *> *_launched;
}

- (void)setSession:(id)session {
  _session = session;
}

- (id)_XCT_testRunnerReadyWithCapabilities:(id)capabilities {
  DTXRemoteInvocationReceipt *r = Receipt(MakeConfiguration());
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    [self->_session _IDE_startExecutingTestPlanWithProtocolVersion:@36];
    [self driveTests];
  });
  return r;
}
- (void)driveTests {
  id options = [[NSClassFromString(@"XCTTestEnumerationOptions") alloc] initWithIncludeAllTestIdentifiers:YES includeParallelizableTestIdentifierGroups:NO];
  [[_session _IDE_enumerateTests:options] handleCompletion:^(id result, NSError *error) {
    NSArray *tests = Selected([[result allTestIdentifiers] sortedIdentifiers]);
    if (error) {
      SREmit(@{ @"event": @"error", @"message": error.localizedDescription });
    } else if ([SRTestPlan()[@"list"] boolValue]) {
      SREmit(@{ @"event": @"list", @"tests": [[tests valueForKey:@"identifierString"] sortedArrayUsingSelector:@selector(compare:)] });
    } else if (tests.count) {
      id set = [[NSClassFromString(@"XCTTestIdentifierSet") alloc] initWithArray:tests];
      [[self->_session _IDE_executeTestsWithIdentifiersToRun:set identifiersToSkip:[NSClassFromString(@"XCTTestIdentifierSet") new]]
          handleCompletion:^(id value, NSError *e) {
            [self->_session _IDE_shutdown];
          }];
      return;
    }
    [self->_session _IDE_shutdown];
  }];
}
- (id)_XCT_didFailToBootstrapWithError:(NSError *)error {
  SREmit(@{ @"event": @"error", @"message": error.localizedDescription ?: @"the tests couldn't start" });
  return Receipt(nil);
}
- (id)_XCT_initializationForUITestingDidFailWithError:(NSError *)error {
  return [self _XCT_didFailToBootstrapWithError:error];
}
- (id)_XCT_didBeginExecutingTestPlan {
  SREmit(@{ @"event": @"begin" });
  return Receipt(nil);
}
- (id)_XCT_didFinishExecutingTestPlan {
  SREmit(@{ @"event": @"end" });
  return Receipt(nil);
}
- (id)_XCT_logDebugMessage:(NSString *)message {
  if (getenv("XCTEST_VERBOSE")) {
    LOG("%s", message.UTF8String);
  }
  return Receipt(nil);
}

- (void)report:(NSString *)event test:(id)identifier issue:(id)issue {
  id context = [issue sourceCodeContext];
  id location = [context location] ?: [context fallbackLocation];
  NSMutableDictionary *e = [@{ @"event": event, @"test": Identifier(identifier), @"message": [issue compactDescription] ?: @"" } mutableCopy];
  e[@"detail"] = [[issue detailedDescription] isEqual:e[@"message"]] ? nil : [issue detailedDescription];
  e[@"file"] = [location fileURL].path;
  e[@"line"] = [location fileURL] ? @([location lineNumber]) : nil;
  NSMutableArray *callers = [NSMutableArray array];
  for (id frame in [context callStack]) {
    id symbol = [frame symbolInfoWithError:nil], place = [symbol location];
    if ([place fileURL]) {
      [callers addObject:@{ @"symbol": [symbol symbolName] ?: @"", @"file": [place fileURL].path, @"line": @([place lineNumber]) }];
    }
  }
  e[@"callers"] = callers.count ? callers : nil;
  e[@"severity"] = [issue respondsToSelector:@selector(severity)] ? @([issue severity]) : nil;
  SREmit(e);
}

- (id)_XCT_testSuiteWithIdentifier:(id)identifier didStartAt:(NSString *)date traits:(id)traits {
  SREmit(@{ @"event": @"suite", @"suite": Identifier(identifier) });
  return Receipt(nil);
}
- (id)_XCT_testSuiteWithIdentifier:(id)identifier didStartAt:(NSString *)date {
  return [self _XCT_testSuiteWithIdentifier:identifier didStartAt:date traits:nil];
}
- (id)_XCT_testSuiteWithIdentifier:(id)identifier didFinishAt:(NSString *)date runCount:(NSNumber *)runs skipCount:(NSNumber *)skips
                      failureCount:(NSNumber *)failures expectedFailureCount:(NSNumber *)expected
            uncaughtExceptionCount:(NSNumber *)exceptions testDuration:(NSNumber *)test totalDuration:(NSNumber *)total {
  return Receipt(nil);
}
- (id)_XCT_testSuiteWithIdentifier:(id)identifier didRecordIssue:(id)issue {
  [self report:@"issue" test:identifier issue:issue];
  return Receipt(nil);
}
- (id)_XCT_testSuiteWithIdentifier:(id)identifier wasSkippedWithMessage:(NSString *)message sourceCodeContext:(id)context {
  return [self _XCT_testCaseWithIdentifier:identifier wasSkippedWithMessage:message sourceCodeContext:context];
}

- (id)_XCT_testCaseDidStartWithIdentifier:(id)identifier testCaseRunConfiguration:(id)configuration traits:(id)traits {
  struct stat output;
  fstat(STDERR_FILENO, &output);
  NSMutableDictionary *e = [@{ @"event": @"start", @"test": Identifier(identifier), @"printed": @(output.st_size) } mutableCopy];
  e[@"name"] = [traits displayName];
  SREmit(e);
  return Receipt(nil);
}
- (id)_XCT_testCaseDidStartWithIdentifier:(id)identifier testCaseRunConfiguration:(id)configuration {
  return [self _XCT_testCaseDidStartWithIdentifier:identifier testCaseRunConfiguration:configuration traits:nil];
}
- (id)_XCT_testCaseWithIdentifier:(id)identifier didFinishWithStatus:(NSString *)status duration:(NSNumber *)duration {
  SREmit(@{ @"event": @"finish", @"test": Identifier(identifier), @"status": status ?: @"", @"duration": duration ?: @0 });
  return Receipt(nil);
}
- (id)_XCT_testCaseWithIdentifier:(id)identifier didRecordIssue:(id)issue {
  [self report:@"issue" test:identifier issue:issue];
  return Receipt(nil);
}
- (id)_XCT_testWithIdentifier:(id)identifier didRecordIssue:(id)issue {
  return [self _XCT_testCaseWithIdentifier:identifier didRecordIssue:issue];
}
- (id)_XCT_testCaseWithIdentifier:(id)identifier didRecordExpectedFailure:(id)failure {
  [self report:@"expectedFailure" test:identifier issue:[failure issue]];
  return Receipt(nil);
}
- (id)_XCT_testCaseWithIdentifier:(id)identifier wasSkippedWithMessage:(NSString *)message sourceCodeContext:(id)context {
  NSMutableDictionary *e = [@{ @"event": @"skip", @"test": Identifier(identifier), @"message": message ?: @"" } mutableCopy];
  id location = [context location];
  e[@"file"] = [location fileURL].path;
  e[@"line"] = [location fileURL] ? @([location lineNumber]) : nil;
  SREmit(e);
  return Receipt(nil);
}

- (id)_XCT_testCaseWithIdentifier:(id)identifier willStartActivity:(id)activity {
  NSMutableDictionary *e = [@{ @"event": @"activity", @"test": Identifier(identifier), @"id": [activity uuid].UUIDString ?: @"",
                               @"title": [activity title] ?: @"" } mutableCopy];
  e[@"parent"] = [activity parentID].UUIDString;
  SREmit(e);
  return Receipt(nil);
}
- (id)_XCT_testCaseWithIdentifier:(id)identifier didFinishActivity:(id)activity {
  NSString *folder = SRTestPlan()[@"attachments"];
  for (id attachment in folder ? [activity attachments] : @[]) {
    [attachment prepareForEncoding];
    NSString *name = [attachment name] ?: [activity title] ?: @"";
    NSString *file = [NSString stringWithFormat:@"%@.%@", NSUUID.UUID.UUIDString, [UTType typeWithIdentifier:[attachment uniformTypeIdentifier]].preferredFilenameExtension ?: @"data"];
    NSString *path = [folder stringByAppendingPathComponent:file];
    if ([[attachment payload] writeToFile:path atomically:YES]) {
      SREmit(@{ @"event": @"attachment", @"test": Identifier(identifier), @"name": name, @"path": path });
    }
  }
  return Receipt(nil);
}

// Launching the app under test, which XCUITest leaves to Xcode: the launch's progress ends with 1.
- (id)_XCT_launchProcessWithPath:(NSString *)path bundleID:(NSString *)bundleID arguments:(NSArray *)arguments environmentVariables:(NSDictionary *)environment {
  DTXRemoteInvocationReceipt *launched = [NSClassFromString(@"DTXRemoteInvocationReceipt") new];
  NSNumber *token;
  @synchronized(self) {
    _launches = _launches ?: [NSMutableDictionary dictionary];
    token = @(_launches.count + 1);
    _launches[token] = launched;
    _launched = _launched ?: [NSMutableDictionary dictionary];
    _launched[token] = bundleID;
  }
  SRLaunchApp(bundleID, path, arguments, environment, ^(NSError *error) {
    [launched invokeCompletionWithReturnValue:error ? nil : @1 error:error];
  });
  return Receipt(token);
}
- (id)_XCT_terminateProcess:(NSNumber *)token {
  DTXRemoteInvocationReceipt *terminated = [NSClassFromString(@"DTXRemoteInvocationReceipt") new];
  NSString *bundleID;
  @synchronized(self) {
    bundleID = _launched[token];
  }
  SRTerminateApp(bundleID, ^(NSError *error) {
    [terminated invokeCompletionWithReturnValue:nil error:error];
  });
  return terminated;
}
- (id)_XCT_getProgressForLaunch:(NSNumber *)token {
  @synchronized(self) {
    return _launches[token];
  }
}

// Whatever else XCTest tells Xcode (performance measurements, stalls, crash reports) is acknowledged.
- (NSMethodSignature *)methodSignatureForSelector:(SEL)sel {
  Protocol *channel = objc_getProtocol("XCTMessagingChannel_RunnerToIDE");
  struct objc_method_description d = protocol_getMethodDescription(channel, sel, YES, YES);
  return d.types ? [NSMethodSignature signatureWithObjCTypes:d.types] : [super methodSignatureForSelector:sel];
}
- (void)forwardInvocation:(NSInvocation *)inv {
  if (getenv("XCTEST_VERBOSE")) {
    LOG("Xcode would get %s", sel_getName(inv.selector));
  }
  if (inv.methodSignature.methodReturnType[0] == '@') {
    __autoreleasing id receipt = Receipt(nil);
    [inv setReturnValue:&receipt];
  }
}
- (BOOL)respondsToSelector:(SEL)sel {
  return [super respondsToSelector:sel] || protocol_getMethodDescription(objc_getProtocol("XCTMessagingChannel_RunnerToIDE"), sel, YES, YES).name;
}
@end

static SRIDE *IDE(void) {
  static SRIDE *ide;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    ide = [SRIDE new];
  });
  return ide;
}
id SRIDEProxy(void) {
  return IDE();
}
void SRIDESessionStarted(id session) {
  [IDE() setSession:session];
}
