// test.m — `skyroom test` (docs/xctest.md): runs the tests of an app, a test bundle or an .xctestrun file in SkyRoom, with
// xctest.dylib in the process they run in, which reports each test over a FIFO as it starts and ends.
#import "../client.h"
#import "closed/closed.h"
#import "running/running.h"
#import "coverage.h"
#import "testtarget.h"
#include <copyfile.h>
#include <fcntl.h>
#include <poll.h>
#include <sys/stat.h>
#include <sys/wait.h>

extern char **environ;

// One launch of a test process.
@interface TestLaunch : NSObject
@property int status;          // wait(2)'s
@property BOOL began, ended;   // the test plan did
@property(copy) NSString *error;
@property(copy) NSString *crash;   // what macOS says about it, with the backtrace
@property BOOL hasReport;          // else the backtrace may be of another crash
@property BOOL timedOut;
@property(readonly) NSMutableDictionary<NSString *, NSMutableDictionary *> *running;   // started, not finished
@property(readonly) NSMutableArray<NSString *> *order;                                 // running's keys, oldest first
@property(readonly) NSMutableArray<NSString *> *finished;
@property(readonly) NSMutableData *output;
@property NSUInteger shown;    // of the output, with -v
@end
@implementation TestLaunch
- (instancetype)init {
  if ((self = [super init])) {
    _running = [NSMutableDictionary dictionary];
    _order = [NSMutableArray array];
    _finished = [NSMutableArray array];
    _output = [NSMutableData data];
  }
  return self;
}
- (NSString *)death {
  if (self.timedOut) {
    return @"timed out";
  }
  int st = self.status;
  return WIFSIGNALED(st) ? [NSString stringWithFormat:@"crashed (%s)", strsignal(WTERMSIG(st))] : [NSString stringWithFormat:@"exited with status %d", WEXITSTATUS(st)];
}
// XCTest ends the process to stop a test that failed with continueAfterFailure = NO; the others are for the next one.
- (BOOL)interrupted {
  int st = self.status;
  return WIFEXITED(st) && WEXITSTATUS(st) == 75;
}
// The one that was running when the process died, or whose code crashed: nil if that can't be told. What a run loop calls may be another
// test's than the one that runs the loop.
- (NSString *)culprit {
  NSString *crashed = self.hasReport ? [self.crash componentsSeparatedByString:@"CFRunLoopRun"].firstObject : nil;
  NSArray *named = self.order.count == 1 ? self.order : [self.order filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *test, id b) {
    NSString *symbol = [NSRegularExpression escapedPatternForString:[test stringByReplacingOccurrencesOfString:@"/" withString:@"."]];
    return crashed && [crashed rangeOfString:[@"(?<![\\w.])" stringByAppendingString:symbol] options:NSRegularExpressionSearch].length;
  }]];
  return named.count == 1 ? named[0] : nil;
}
// The tests that needn't run again. The cases of one with arguments end one by one, and XCTest doesn't say which is the last: if the process
// died, those that ended last may not have been all. Unless it ran nothing else, or that test could run again forever.
- (NSArray<NSString *> *)done {
  NSMutableOrderedSet *done = [NSMutableOrderedSet orderedSetWithArray:self.finished];
  NSString *last = self.finished.lastObject;
  if (!self.ended) {
    [done removeObjectsInArray:self.order];
    if ([last hasSuffix:@":)"] && done.count + self.order.count > 1) {
      [done removeObject:last];
    }
  }
  return done.array;
}
- (NSString *)whatIsKnown {
  NSArray *lines = [[self outputFrom:0] componentsSeparatedByString:@"\n"];
  NSString *last = [[lines subarrayWithRange:NSMakeRange(lines.count - MIN(lines.count, 10), MIN(lines.count, 10))] componentsJoinedByString:@"\n"];
  return self.crash && !self.timedOut ? [NSString stringWithFormat:@"%@\nlast output:\n%@", self.crash, last] : last;
}
// What the process printed from `offset` on, without XCTest's and Swift Testing's own progress and libobjc's warnings.
- (NSString *)outputFrom:(NSUInteger)offset {
  NSData *data = [self.output subdataWithRange:NSMakeRange(offset, self.output.length - offset)];
  NSString *all = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
  NSMutableArray *lines = [NSMutableArray array];
  static NSRegularExpression *noise;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    noise = [NSRegularExpression regularExpressionWithPattern:@"^(objc\\[\\d+\\]: Class |[◇✔✘➜↳] |Test (Case|Suite) '|\\t Executed \\d)" options:0 error:nil];
  });
  for (NSString *l in [all componentsSeparatedByString:@"\n"]) {
    NSString *line = [l stringByReplacingOccurrencesOfString:@"XCTestOutputBarrier" withString:@""];
    if (line.length && ![noise firstMatchInString:line options:0 range:NSMakeRange(0, line.length)]) {
      [lines addObject:line];
    }
  }
  return [lines componentsJoinedByString:@"\n"];
}
// What was printed before `end` and not shown yet, without the marks by which Xcode tells the tests' output apart, and without what
// libobjc says of two frameworks of iOS that have the same class.
- (NSData *)outputToShow:(NSUInteger)end wholeLines:(BOOL)wholeLines {
  NSRange rest = NSMakeRange(self.shown, MAX(MIN(end, self.output.length), self.shown) - self.shown);
  if (wholeLines) {
    NSRange newline = [self.output rangeOfData:[NSData dataWithBytes:"\n" length:1] options:NSDataSearchBackwards range:rest];
    rest.length = newline.length ? NSMaxRange(newline) - rest.location : 0;
  }
  self.shown += rest.length;
  NSStringEncoding bytes = NSISOLatin1StringEncoding;
  NSMutableString *text = [[NSMutableString alloc] initWithData:[self.output subdataWithRange:rest] encoding:bytes];
  for (NSString *left in @[ @"XCTestOutputBarrier", @"\\xE2\\x80\\x8B",
                            @"(?m)^objc\\[\\d+\\]: Class \\S+ is implemented in both /[^\n]*/RuntimeRoot/[^\n]* and /[^\n]*/RuntimeRoot/[^\n]*\n" ]) {
    [text replaceOccurrencesOfString:left withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
  }
  return [text dataUsingEncoding:bytes];
}
@end

@interface TestRun : NSObject
@property NSDictionary *options;
@property NSDictionary<NSString *, NSString *> *variables;   // for the tests' process and the app
@property NSArray<NSString *> *appArguments;
@property NSArray<NSString *> *covered;   // with --coverage: the binaries that count their lines
@property NSDictionary<NSString *, NSIndexSet *> *changed;
@property NSTimeInterval timeout;
@property BOOL verbose, list;
@end

@implementation TestRun {
  NSMutableArray<NSDictionary *> *_results;   // { target, test, name, status, duration, issues, output, profile }
  NSMutableDictionary<NSString *, NSMutableDictionary *> *_resultOf;   // by target/test
  NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *_selected;   // the tests that XCTest was asked to run, by target
  NSMutableArray<NSDictionary *> *_work;      // { target, shard, shards }
  NSString *_directory;
}

- (instancetype)init {
  if ((self = [super init])) {
    _results = [NSMutableArray array];
    _resultOf = [NSMutableDictionary dictionary];
    _selected = [NSMutableDictionary dictionary];
    _work = [NSMutableArray array];
    char dir[PATH_MAX];
    snprintf(dir, sizeof dir, "%sskyroom-test.XXXXXX", NSTemporaryDirectory().fileSystemRepresentation);
    _directory = @(mkdtemp(dir));
  }
  return self;
}
static NSString *ClosedPath(NSArray<TestTarget *> *targets) {
  for (TestTarget *t in targets) {
    for (NSString *path in t.isMac ? @[ t.platform, t.host, t.bundle ] : @[]) {
      if (SRIsClosed(path)) {
        return path;
      }
    }
  }
  return nil;
}
// The targets at `path`, or nil and why not. An .xctestrun file of a macOS app that is in a closed folder runs from a copy of all
// products beside it, which this process may make. An app or a bundle doesn't say what it needs from beside it.
- (NSArray<TestTarget *> *)targetsAt:(NSString *)path app:(NSString *)app error:(NSString **)error {
  NSArray<TestTarget *> *targets = [TestTarget targetsAtPath:path app:app error:error];
  if ([path hasSuffix:@".xctestrun"] && ClosedPath(targets) && !SRIsClosed(TestTarget.developerDirectory)) {
    NSString *whole = path.stringByDeletingLastPathComponent;
    NSString *copy = [_directory stringByAppendingPathComponent:whole.lastPathComponent];
    @synchronized(_directory) {
      if (copyfile(whole.fileSystemRepresentation, copy.fileSystemRepresentation, NULL, COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE)) {
        *error = [NSString stringWithFormat:@"can't copy %@: %s", whole, strerror(errno)];
        return nil;
      }
    }
    targets = [TestTarget targetsAtPath:[copy stringByAppendingPathComponent:path.lastPathComponent] app:app error:error];
  }
  NSString *closed = ClosedPath(targets);
  if (closed) {
    *error = [NSString stringWithFormat:@"%@ is in a folder that macOS guards, such as Documents, and the tests can't read it there. Put it into another one", closed];
    return nil;
  }
  return targets;
}
- (void)cleanUp {
  @synchronized(_directory) {
    [NSFileManager.defaultManager removeItemAtPath:_directory error:nil];
  }
}

// ---------------------------------------------------------------- what it prints
static NSString *Colored(NSString *s, int color) {
  return isatty(1) ? [NSString stringWithFormat:@"\033[%dm%@\033[0m", color, s] : s;
}
static NSString *Place(NSDictionary *issue) {
  if (!issue[@"file"]) {
    return @"";
  }
  NSString *here = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingString:@"/"];
  NSString *file = [issue[@"file"] hasPrefix:here] ? [issue[@"file"] substringFromIndex:here.length] : issue[@"file"];
  return [NSString stringWithFormat:@"%@:%@: ", file, issue[@"line"]];
}
static NSString *Indented(NSString *s, NSString *indent) {
  return [indent stringByAppendingString:[s stringByReplacingOccurrencesOfString:@"\n" withString:[@"\n" stringByAppendingString:indent]]];
}
static void Drain(int fd, NSMutableData *data);
static BOOL Failed(NSDictionary *result) {
  return ![@[ @"passed", @"skipped", @"expected failure" ] containsObject:result[@"status"]];
}
// A test with arguments fails when it does with one of them.
static void AddCase(NSMutableDictionary *result, NSString *status, NSNumber *duration) {
  if (!result[@"status"] || !Failed(result)) {
    result[@"status"] = status;
  }
  result[@"duration"] = @(MAX([result[@"duration"] doubleValue], duration.doubleValue));
}

- (void)printResult:(NSDictionary *)r {
  if (gJSON) {
    PrintJSON(r);
    return;
  }
  BOOL failed = Failed(r);
  NSString *mark = failed ? Colored(@"✗", 31) : [r[@"status"] isEqual:@"skipped"] ? Colored(@"-", 33) : Colored(@"✓", 32);
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@ %@", mark, r[@"test"]];
  if (r[@"name"]) {
    [s appendFormat:@" \"%@\"", r[@"name"]];
  }
  if (![r[@"status"] isEqual:@"passed"]) {
    [s appendFormat:@" %@", r[@"status"]];
  }
  if (r[@"duration"]) {
    [s appendFormat:@" (%.3f s)", [r[@"duration"] doubleValue]];
  }
  for (NSDictionary *i in r[@"issues"]) {
    NSString *text = [Place(i) stringByAppendingString:i[@"message"]];
    [s appendFormat:@"\n%@", Indented(i[@"detail"] ? [text stringByAppendingFormat:@"\n%@", i[@"detail"]] : text, @"    ")];
  }
  if ([r[@"output"] length]) {
    [s appendFormat:@"\n    It printed:\n%@", Indented(r[@"output"], @"      ")];
  }
  puts(s.UTF8String);
}

- (void)add:(NSDictionary *)result {
  @synchronized(self) {
    [self printResult:result];
    fflush(stdout);
    NSString *key = [NSString stringWithFormat:@"%@/%@", result[@"target"], result[@"test"]];
    NSMutableDictionary *before = _resultOf[key];
    if (before && (result[@"duration"] || ![result[@"status"] isEqual:@"failed"])) {   // Swift Testing: a test's cases, run one after another
      AddCase(before, result[@"status"], result[@"duration"]);
      before[@"output"] = result[@"output"] ?: before[@"output"];
      before[@"issues"] = [before[@"issues"] arrayByAddingObjectsFromArray:result[@"issues"]];
    } else {
      _resultOf[key] = [result mutableCopy];
      [_results addObject:_resultOf[key]];
    }
  }
}
// A failure that isn't one test's.
- (void)failTarget:(TestTarget *)target message:(NSString *)message output:(NSString *)output {
  [self add:@{ @"target": target.name, @"test": target.name, @"status": @"failed", @"issues": @[ @{ @"message": message } ], @"output": output ?: @"" }];
}

// ---------------------------------------------------------------- one process
- (NSArray<NSString *> *)environmentFor:(TestTarget *)target plan:(NSString *)plan clock:(NSString *)clock insert:(NSString **)insert {
  NSMutableDictionary<NSString *, NSString *> *env = [NSMutableDictionary dictionary];
  for (char **e = environ; *e; e++) {
    char *eq = strchr(*e, '=');
    if (eq) {
      env[[[NSString alloc] initWithBytes:*e length:eq - *e encoding:NSUTF8StringEncoding]] = @(eq + 1);
    }
  }
  NSMutableDictionary *given = [target.environment mutableCopy];
  given[@"OS_ACTIVITY_DT_MODE"] = nil;   // Xcode's: has the system print what each of its libraries logs, hundreds of lines
  [env addEntriesFromDictionary:given];
  NSString *platform = target.platform;
  NSString *(^join)(NSString *, NSArray *) = ^(NSString *first, NSArray *more) {
    return [first.length ? [@[ first ] arrayByAddingObjectsFromArray:more] : more componentsJoinedByString:@":"];
  };
  env[@"DYLD_FRAMEWORK_PATH"] = join(env[@"DYLD_FRAMEWORK_PATH"], @[ [platform stringByAppendingPathComponent:@"Library/Frameworks"],
                                                                     [platform stringByAppendingPathComponent:@"Library/PrivateFrameworks"] ]);
  env[@"DYLD_LIBRARY_PATH"] = join(env[@"DYLD_LIBRARY_PATH"], @[ [platform stringByAppendingPathComponent:@"usr/lib"] ]);
  NSMutableArray *libraries = [NSMutableArray arrayWithObject:[SROwnApp() stringByAppendingFormat:@"/Contents/Resources/lib/%@.dylib", target.isMac ? @"xctest-mac" : @"xctest"]];
  if ([target.host hasSuffix:@".app"] && !target.isUITest) {
    [libraries addObject:[platform stringByAppendingPathComponent:@"usr/lib/libXCTestBundleInject.dylib"]];
    env[@"XCTestBundleInjectPath"] = libraries.lastObject;   // from where Swift Testing inserts it into the process of an exit test
  }
  for (NSString *l in [env[@"DYLD_INSERT_LIBRARIES"] componentsSeparatedByString:@":"]) {
    if (l.length && ![l.lastPathComponent isEqualToString:@"libXCTestBundleInject.dylib"]) {
      [libraries addObject:l];
    }
  }
  *insert = [libraries componentsJoinedByString:@":"];
  [env removeObjectForKey:@"DYLD_INSERT_LIBRARIES"];
  env[@"SKYROOM_TEST"] = plan;
  if (self.options[@"sandbox"]) {
    env[@"SANDBOX"] = @"1";
  }
  if (!self.options[@"window"]) {
    env[@"AUDIO_MUTE"] = @"1";
  }
  [env addEntriesFromDictionary:self.variables];
  if (self.variables[@"CLOCK_RATE"]) {
    env[@"CLOCK_SHARED"] = clock;
  }
  if (self.covered) {   // %c: written as the lines run, for a process that is killed. %4m: one that starts again adds to the same files
    env[@"LLVM_PROFILE_FILE"] = [clock stringByAppendingString:@"-%c%4m.profraw"];
  }
  NSMutableArray *list = [NSMutableArray array];
  for (NSString *k in env) {
    [list addObject:[NSString stringWithFormat:@"%@=%@", k, env[k]]];
  }
  return list;
}

// UI tests: how the runner has SkyRoom launch the app they test.
- (NSDictionary *)automationFor:(TestTarget *)target profile:(NSString *)profile clock:(NSString *)clock {
  NSString *insert;
  NSMutableDictionary *env = [NSMutableDictionary dictionary];
  for (NSString *kv in [self environmentFor:target plan:@"" clock:clock insert:&insert]) {
    NSRange eq = [kv rangeOfString:@"="];
    env[[kv substringToIndex:eq.location]] = [kv substringFromIndex:NSMaxRange(eq)];
  }
  [env removeObjectForKey:@"SKYROOM_TEST"];
  NSMutableDictionary *launch = [@{ @"env": env, @"insert": insert, @"profile": profile } mutableCopy];
  launch[@"device"] = self.options[@"device"];
  AskForRuntime(launch, self.options);
  launch[@"headless"] = self.options[@"window"] ? nil : @YES;
  launch[@"writable"] = self.covered && !target.isMac ? @[ _directory ] : nil;
  char server[1024];
  skyroomd_socket_path(server, sizeof server);
  NSMutableDictionary *plan = [@{ @"app": target.app, @"launch": launch, @"server": @(server),
                                  @"automationSupport": [target.platform stringByAppendingPathComponent:@"Library/PrivateFrameworks/XCTAutomationSupport.framework/XCTAutomationSupport"] } mutableCopy];
  plan[@"appArguments"] = target.appArguments;
  plan[@"appEnvironment"] = target.appEnvironment;
  plan[@"products"] = target.products;
  return plan;
}

// Launches the target's host with `plan` and follows it to its end.
- (TestLaunch *)launch:(TestTarget *)target plan:(NSDictionary *)overrides profile:(NSString *)profile {
  TestLaunch *launch = [TestLaunch new];
  NSString *base = [_directory stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  NSString *events = [base stringByAppendingString:@".events"], *planFile = [base stringByAppendingString:@".json"],
           *clock = [base stringByAppendingString:@".clock"];
  NSMutableDictionary *plan = [@{ @"bundle": target.bundle, @"module": target.module } mutableCopy];
  [plan addEntriesFromDictionary:overrides];
  plan[@"events"] = events;
  plan[@"attachments"] = self.options[@"attachments"] && target.isMac ? _directory : self.options[@"attachments"];   // where a macOS app may write
  if (target.isUITest) {
    [plan addEntriesFromDictionary:[self automationFor:target profile:profile clock:clock]];
  }
  [[NSJSONSerialization dataWithJSONObject:plan options:0 error:nil] writeToFile:planFile atomically:YES];
  mkfifo(events.fileSystemRepresentation, 0600);
  int fifo = open(events.fileSystemRepresentation, O_RDWR | O_NONBLOCK | O_CLOEXEC);   // open for writing too: it never ends
  NSString *output = [base stringByAppendingString:@".output"];
  int written = open(output.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
  int printed = open(output.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);

  NSString *insert;
  NSArray *env = [self environmentFor:target plan:planFile clock:clock insert:&insert];
  NSMutableDictionary *req = [@{ @"action": @"run", @"env": env, @"insert": insert, @"profile": profile,
                                 @"cwd": NSFileManager.defaultManager.currentDirectoryPath, @"owner": SROwnerOf(getppid()) ?: @"",
                                 @"argv": [[@[ target.host ] arrayByAddingObjectsFromArray:target.arguments ?: @[]] arrayByAddingObjectsFromArray:self.appArguments] } mutableCopy];
  req[@"device"] = self.options[@"device"];
  AskForRuntime(req, self.options);
  if (!self.options[@"window"]) {
    req[@"headless"] = @YES;
  }
  NSMutableArray *writable = [NSMutableArray arrayWithObject:_directory];
  if (self.options[@"attachments"]) {
    [writable addObject:self.options[@"attachments"]];
  }
  if (plan[@"server"]) {
    [writable addObject:plan[@"server"]];
  }
  req[@"writable"] = target.isMac ? nil : writable;
  NSDictionary *problem = nil;
  int server = Connect(YES, &problem), null = open("/dev/null", O_RDONLY | O_CLOEXEC);
  int fds[3] = { null, written, written };
  if (server < 0 || skyroomd_send(server, (__bridge CFDictionaryRef)req, fds, 3)) {
    launch.error = problem[@"error"] ?: @"cannot reach SkyRoom";
  }
  close(null);
  close(written);

  NSMutableData *pending = [NSMutableData data];
  NSDate *progress = NSDate.date;
  pid_t pid = 0;
  BOOL alive = !launch.error;
  while (alive) {
    struct pollfd p[2] = { { server, POLLIN }, { fifo, POLLIN } };
    poll(p, 2, 500);
    if (p[0].revents) {
      NSDictionary *msg = Receive(server);
      pid = [msg[@"pid"] intValue] ?: pid;
      launch.crash = msg[@"crash"] ?: launch.crash;
      launch.hasReport |= [msg[@"hasReport"] boolValue];
      if (msg[@"exit"]) {
        launch.status = [msg[@"exit"] intValue];
        alive = NO;
      } else if (!msg || msg[@"error"]) {
        launch.error = msg[@"error"] ?: @"lost connection to SkyRoom";
        alive = NO;
      }
    }
    Drain(printed, launch.output);
    NSUInteger before = launch.output.length;   // whatever ended before this was printed has said so in the FIFO
    Drain(fifo, pending);
    Drain(printed, launch.output);
    if ([self handle:pending launch:launch target:target profile:profile]) {
      progress = NSDate.date;
    }
    [self showOutputOf:launch upTo:alive ? before : launch.output.length wholeLines:alive];
    // an app may keep running after its tests, and its start is no test that takes too long
    NSTimeInterval limit = launch.ended ? 10 : launch.began || !self.timeout ? self.timeout : MAX(self.timeout, 120);
    if (alive && limit > 0 && !launch.timedOut && -progress.timeIntervalSinceNow > limit) {
      if (pid) {
        launch.timedOut = YES;
        kill(pid, SIGKILL);
      } else {
        launch.error = [NSString stringWithFormat:@"%@ didn't start in %g s", target.host.lastPathComponent, limit];
        alive = NO;
      }
    }
  }
  if (server >= 0) {
    close(server);
  }
  close(printed);
  close(fifo);
  return launch;
}

static void Drain(int fd, NSMutableData *data) {
  char buf[65536];
  ssize_t n;
  while ((n = read(fd, buf, sizeof buf)) > 0) {
    [data appendBytes:buf length:n];
  }
}

- (void)showOutputOf:(TestLaunch *)launch upTo:(NSUInteger)end wholeLines:(BOOL)wholeLines {
  if (self.verbose) {
    NSData *text = [launch outputToShow:end wholeLines:wholeLines];
    write(gJSON ? 2 : 1, text.bytes, text.length);
  }
}

// Takes the whole events out of `pending`; whether a test (or the run) started or ended.
- (BOOL)handle:(NSMutableData *)pending launch:(TestLaunch *)launch target:(TestTarget *)target profile:(NSString *)profile {
  BOOL progress = NO;
  const char *end;
  while ((end = memchr(pending.bytes, '\n', pending.length))) {
    NSRange line = NSMakeRange(0, end - (const char *)pending.bytes);
    NSDictionary *e = [NSJSONSerialization JSONObjectWithData:[pending subdataWithRange:line] options:0 error:nil];
    [pending replaceBytesInRange:NSMakeRange(0, line.length + 1) withBytes:NULL length:0];
    progress |= [self handleEvent:e launch:launch target:target profile:profile];
  }
  return progress;
}

- (BOOL)handleEvent:(NSDictionary *)e launch:(TestLaunch *)launch target:(TestTarget *)target profile:(NSString *)profile {
  NSString *event = e[@"event"], *test = e[@"test"];
  NSMutableDictionary *r = test ? launch.running[test] : nil;
  if ([event isEqual:@"begin"]) {
    launch.began = YES;
    return YES;
  }
  if ([event isEqual:@"end"]) {
    launch.ended = YES;
    return YES;
  }
  if ([event isEqual:@"error"]) {
    launch.error = e[@"message"];
  } else if ([event isEqual:@"list"]) {
    for (NSString *t in e[@"tests"]) {
      gJSON ? PrintJSON(@{ @"target": target.name, @"test": t }) : (void)printf("%s/%s\n", target.name.UTF8String, t.UTF8String);
    }
  } else if ([event isEqual:@"selected"]) {
    @synchronized(self) {
      _selected[target.name] = _selected[target.name] ?: [NSMutableSet set];
      [_selected[target.name] addObjectsFromArray:e[@"tests"]];
    }
  } else if ([event isEqual:@"start"] && r) {   // with other arguments, at the same time
    r[@"cases"] = @([r[@"cases"] intValue] + 1);
    return YES;
  } else if ([event isEqual:@"start"]) {
    r = [@{ @"target": target.name, @"test": test, @"profile": profile, @"issues": [NSMutableArray array], @"offset": e[@"printed"] } mutableCopy];
    r[@"name"] = e[@"name"];
    launch.running[test] = r;
    [launch.order addObject:test];
    return YES;
  } else if ([event isEqual:@"issue"]) {
    NSMutableDictionary *issue = [@{ @"message": e[@"message"] } mutableCopy];
    issue[@"detail"] = e[@"detail"];
    issue[@"file"] = e[@"file"];
    issue[@"line"] = e[@"line"];
    issue[@"callers"] = e[@"callers"];
    if (r) {
      [r[@"issues"] addObject:issue];
    } else {   // a suite's: its setup
      [self add:@{ @"target": target.name, @"test": test, @"profile": profile, @"status": @"failed", @"issues": @[ issue ] }];
    }
  } else if ([event isEqual:@"attachment"] && r) {
    NSString *path = [self.options[@"attachments"] stringByAppendingPathComponent:[e[@"path"] lastPathComponent]];
    if (!target.isMac || [NSFileManager.defaultManager moveItemAtPath:e[@"path"] toPath:path error:nil]) {
      r[@"attachments"] = [r[@"attachments"] ?: @[] arrayByAddingObject:@{ @"name": e[@"name"], @"path": path }];
    }
  } else if ([event isEqual:@"skip"] && r) {
    [r[@"issues"] addObject:@{ @"message": e[@"message"] }];
  } else if ([event isEqual:@"finish"] && r) {
    [self showOutputOf:launch upTo:[e[@"printed"] unsignedIntegerValue] wholeLines:YES];
    AddCase(r, e[@"status"], e[@"duration"]);
    if ([r[@"cases"] intValue] > 0) {
      r[@"cases"] = @([r[@"cases"] intValue] - 1);
      return YES;
    }
    [r removeObjectsForKeys:@[ @"offset", @"cases" ]];
    [launch.running removeObjectForKey:test];
    [launch.order removeObject:test];
    [launch.finished addObject:test];
    [self add:r];
    return YES;
  }
  return NO;
}

// ---------------------------------------------------------------- a target's tests, past crashes
// Says which tests were running when the process died and where it did, before the search for the one that did it.
static void TellOfSearch(TestTarget *target, TestLaunch *l) {
  NSUInteger shown = MIN(l.order.count, 20), before = l.order.count - shown;
  NSString *tests = [[l.order subarrayWithRange:NSMakeRange(before, shown)] componentsJoinedByString:@"\n"];
  tests = before ? [tests stringByAppendingFormat:@"\nand %lu that started before these", before] : tests;
  fprintf(stderr, "%s %s while %lu tests ran at once:\n%s\n%s\nRunning them again to find which one did it\n", target.host.lastPathComponent.UTF8String, l.death.UTF8String,
          l.order.count, Indented(tests, @"  ").UTF8String, l.whatIsKnown.UTF8String);
}

static NSArray<NSArray *> *Halves(NSArray *tests) {
  NSUInteger half = tests.count / 2;
  return @[ [tests subarrayWithRange:NSMakeRange(half, tests.count - half)], [tests subarrayWithRange:NSMakeRange(0, half)] ];
}

// How a process died, in the way that explains another that did, or that no more can run.
typedef NS_OPTIONS(NSUInteger, Deaths) { kCrashed = 1, kHung = 2, kStop = 4 };

// Runs the target's tests, or its shard of them. A process that crashes or hangs is followed by another for the tests that hadn't run.
// If several were running and the backtrace names none of them, one half of them runs again and then the other, and each half that crashes
// does the same. Of tests that hang, each half would take until the timeout, so those run one by one.
- (void)runWork:(NSDictionary *)work profile:(NSString *)profile {
  TestTarget *target = work[@"target"];
  if (target.isMac && self.options[@"window"]) {
    [self failTarget:target message:@"tests of macOS apps run only hidden: leave out --window" output:nil];
    return;
  }
  [self runGroup:nil ofWork:work serial:self.options[@"serial"] != nil done:[NSMutableArray arrayWithArray:target.skip ?: @[]] profile:profile];
}

// The tests in `group`, or all of the work, without those that are `done`. Returns the deaths for which it has reported a test or the target.
- (Deaths)runGroup:(NSArray *)group ofWork:(NSDictionary *)work serial:(BOOL)serial done:(NSMutableArray *)done profile:(NSString *)profile {
  TestTarget *target = work[@"target"];
  Deaths reported = 0;
  while (!group || ![[NSSet setWithArray:group] isSubsetOfSet:[NSSet setWithArray:done]]) {
    NSMutableDictionary *plan = [@{ @"skip": done, @"serial": @(serial), @"list": @(self.list) } mutableCopy];
    plan[@"only"] = group ?: target.only;
    plan[@"shard"] = group ? nil : work[@"shard"];   // they are of this process's share
    plan[@"shards"] = group ? nil : work[@"shards"];
    TestLaunch *l = [self launch:target plan:plan profile:profile];
    [done addObjectsFromArray:l.done];
    if (l.error || (!l.began && !l.ended)) {
      NSString *why = l.error ?: [NSString stringWithFormat:@"the tests didn't start: %@ %@", target.host.lastPathComponent, l.death];
      [self failTarget:target message:why output:[l outputFrom:0]];
      return reported | kStop;
    }
    if (l.ended) {
      break;
    }
    if (!l.order.count && l.finished.count && l.interrupted) {
      continue;
    }
    Deaths death = l.timedOut ? kHung : kCrashed;
    if (!l.order.count) {   // between two tests
      NSString *last = l.finished.lastObject;
      [self failTarget:target message:[NSString stringWithFormat:@"%@ %@ %@", target.host.lastPathComponent, l.death,
                                                                 last ? [@"after " stringByAppendingString:last] : @"before a test started. The tests that were left didn't run"]
                output:[l outputFrom:0]];
      reported |= death;
      if (!last) {
        return reported | kStop;
      }
      continue;
    }
    NSString *culprit = l.culprit;
    if (culprit) {
      NSMutableDictionary *r = l.running[culprit];
      r[@"status"] = l.timedOut ? @"timed out" : @"crashed";
      NSString *message = l.timedOut ? [NSString stringWithFormat:@"still running after %g s", self.timeout] : [NSString stringWithFormat:@"%@ %@", target.host.lastPathComponent, l.death];
      NSMutableDictionary *issue = [@{ @"message": message } mutableCopy];
      issue[@"detail"] = l.timedOut ? nil : l.crash;
      [r[@"issues"] addObject:issue];
      r[@"output"] = [l outputFrom:[r[@"offset"] unsignedIntegerValue]];
      [r removeObjectsForKeys:@[ @"offset", @"cases" ]];
      [done addObject:culprit];
      [self add:r];
      reported |= death;
      continue;
    }
    if (!group) {
      TellOfSearch(target, l);
    }
    Deaths again = 0;
    for (NSArray *suspects in l.timedOut && !serial ? @[ l.order.copy ] : Halves(l.order)) {
      again |= [self runGroup:suspects ofWork:work serial:serial || l.timedOut done:done profile:profile];
      if (again & kStop) {
        return reported | again;
      }
    }
    if (!(again & death)) {
      NSString *message = [NSString stringWithFormat:@"%@ %@ while these ran at once, but not when they ran again: %@",
                                                     target.host.lastPathComponent, l.death, [l.order componentsJoinedByString:@", "]];
      [self add:@{ @"target": target.name, @"test": target.name, @"status": @"failed", @"issues": @[ @{ @"message": message, @"detail": l.whatIsKnown } ] }];
    }
    reported |= again | death;
  }
  return reported;
}

static NSSet<NSString *> *ProfilesOf(NSString *app) {   // nil: SkyRoom didn't say
  NSArray *profiles = [Request(@{ @"action": @"profiles", @"app": app }, YES)[@"apps"] firstObject][@"profiles"];
  return profiles ? [NSSet setWithArray:profiles] : nil;
}
// Runs them, and deletes the data that nobody asked for: of the profiles named here for --jobs, and of the apps that only run UI tests. What
// was there before stays.
- (int)run:(NSArray<TestTarget *> *)targets profiles:(NSArray<NSString *> *)profiles named:(NSArray<NSString *> *)named {
  NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *ours = [NSMutableDictionary dictionary];
  for (TestTarget *t in targets) {
    for (NSString *app in [@[ t.host, t.app ?: t.host ] arrayByAddingObjectsFromArray:t.products ?: @[]]) {
      if (!app.length) {   // the build names no app that these UI tests test
        continue;
      }
      ours[app] = ours[app] ?: [NSMutableSet set];
      [ours[app] addObjectsFromArray:t.isUITest && app == t.host ? profiles : named];
    }
  }
  for (NSString *app in ours) {
    NSSet *before = ProfilesOf(app);
    before ? [ours[app] minusSet:before] : [ours[app] removeAllObjects];
  }
  int status = [self run:targets profiles:profiles];
  for (NSString *app in ours) {
    for (int tries = 0; tries < 50; tries++) {   // SkyRoom ends the tested app only after the one that ran the tests
      [ours[app] intersectSet:ProfilesOf(app) ?: [NSSet set]];
      if (!ours[app].count || !Request(@{ @"action": @"profiles", @"app": app, @"delete": ours[app].allObjects }, YES)[@"error"]) {
        break;
      }
      usleep(100000);
    }
  }
  return status;
}

- (int)run:(NSArray<TestTarget *> *)targets profiles:(NSArray<NSString *> *)profiles {
  NSDate *start = NSDate.date;
  for (TestTarget *t in targets) {
    for (NSUInteger i = 0; i < profiles.count; i++) {
      [_work addObject:profiles.count > 1 ? @{ @"target": t, @"shard": @(i), @"shards": @(profiles.count) } : @{ @"target": t }];
    }
  }
  dispatch_group_t group = dispatch_group_create();
  for (NSString *profile in profiles) {
    dispatch_group_enter(group);
    [NSThread detachNewThreadWithBlock:^{
      for (NSDictionary *work; (work = [self nextWork]);) {
        @autoreleasepool {
          [self runWork:work profile:profile];
        }
      }
      dispatch_group_leave(group);
    }];
  }
  dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
  return [self summarize:-start.timeIntervalSinceNow];
}
- (NSDictionary *)nextWork {
  @synchronized(self) {
    NSDictionary *w = _work.firstObject;
    if (w) {
      [_work removeObjectAtIndex:0];
    }
    return w;
  }
}

// A test that was selected and has no result is a failure. Unless the target has one: that says why its tests didn't run. XCTest may have
// listed a test without the () with which it reports it.
- (void)failMissing {
  BOOL named = self.options[@"only"] || self.options[@"skip"] || self.options[@"jobs"];
  for (NSString *target in _selected) {
    if (_resultOf[[NSString stringWithFormat:@"%@/%@", target, target]]) {
      continue;
    }
    for (NSString *test in [_selected[target].allObjects sortedArrayUsingSelector:@selector(compare:)]) {
      NSString *key = [NSString stringWithFormat:@"%@/%@", target, test];
      if (!_resultOf[key] && !_resultOf[[key stringByAppendingString:@"()"]]) {
        NSString *hint = named ? @". Without --only, --skip and --jobs it also runs tests that it doesn't find by name" : @"";
        [self add:@{ @"target": target, @"test": test, @"status": @"failed",
                     @"issues": @[ @{ @"message": [@"didn't run, and XCTest didn't say why" stringByAppendingString:hint] } ] }];
      }
    }
  }
}

// YES too if a target failed before it told its tests: one of them may have the name.
- (BOOL)hasSelected:(NSString *)only {
  NSString * (^bare)(NSString *) = ^(NSString *name) {
    return [name hasSuffix:@"()"] ? [name substringToIndex:name.length - 2] : name;
  };
  for (NSString *target in _selected) {
    for (NSString *test in _selected[target]) {
      for (NSString *name in @[ test, [NSString stringWithFormat:@"%@/%@", target, test] ]) {
        if ([name hasPrefix:[only stringByAppendingString:@"/"]] || [bare(name) isEqualToString:bare(only)]) {
          return YES;
        }
      }
    }
  }
  return [_results filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"test == target"]].count > 0;
}

- (int)summarize:(NSTimeInterval)seconds {
  [self failMissing];
  NSArray *failed = [_results filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *r, id b) {
    return Failed(r);
  }]];
  NSUInteger skipped = [_results filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"status == 'skipped'"]].count;
  if (self.list) {
    return failed.count ? 1 : 0;
  }
  NSUInteger passed = _results.count - failed.count - skipped;
  NSString *problem = nil;
  NSDictionary *coverage = self.covered && _results.count ? Coverage(self.covered, _directory, self.changed, &problem) : nil;
  if (gJSON) {
    NSMutableDictionary *summary = [@{ @"tests": @(_results.count), @"passed": @(passed), @"failed": @(failed.count), @"skipped": @(skipped), @"duration": @(seconds) } mutableCopy];
    summary[@"coverage"] = coverage;
    PrintJSON(@{ @"summary": summary });
  } else {
    if (failed.count) {
      puts("\nFailed:");
      for (NSDictionary *r in failed) {
        printf("  %s/%s\n", [r[@"target"] UTF8String], [r[@"test"] UTF8String]);
      }
    }
    if (coverage) {
      PrintCoverage(coverage);
    }
    printf("\n%lu tests: %lu passed, %lu failed, %lu skipped (%.1f s)\n", _results.count, passed, failed.count, skipped, seconds);
  }
  NSString *junit = self.options[@"junit"];
  if (junit && ![[self junit:seconds] writeToFile:junit atomically:YES]) {
    return Fail(@"cannot write %@", junit);
  }
  if (!_results.count) {
    return Fail(@"no tests ran");
  }
  for (NSString *only in self.options[@"only"]) {
    if (![self hasSelected:only]) {
      return Fail(@"no test ran for --only %@", only);
    }
  }
  if (problem) {
    return Fail(@"cannot tell which lines ran: %@", problem);
  }
  return failed.count ? 1 : 0;
}

// ---------------------------------------------------------------- JUnit
static NSXMLElement *Element(NSString *name, NSDictionary *attributes, NSString *text) {
  // what XML 1.0 can't hold, e.g. a terminal's escape codes in what a test printed
  static NSCharacterSet *bad;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    NSMutableCharacterSet *c = [NSMutableCharacterSet characterSetWithRange:NSMakeRange(0, 32)];
    [c removeCharactersInString:@"\t\n\r"];
    [c addCharactersInString:@"\uFFFE\uFFFF"];
    bad = c;
  });
  NSXMLElement *e = [NSXMLElement elementWithName:name];
  for (NSString *k in attributes) {
    NSString *v = [[attributes[k] description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    [e addAttribute:[NSXMLNode attributeWithName:k stringValue:[[v componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@""]]];
  }
  if (text) {
    e.stringValue = [[text componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@""];
  }
  return e;
}

- (NSData *)junit:(NSTimeInterval)seconds {
  NSXMLElement *root = Element(@"testsuites", @{ @"time": @(seconds) }, nil);
  NSArray *targets = [[NSOrderedSet orderedSetWithArray:[_results valueForKey:@"target"]] array];
  for (NSString *target in targets) {
    NSArray *results = [_results filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"target == %@", target]];
    NSUInteger failed = 0, skipped = 0;
    NSMutableArray *cases = [NSMutableArray array];
    for (NSDictionary *r in results) {
      NSRange slash = [r[@"test"] rangeOfString:@"/" options:NSBackwardsSearch];
      BOOL suite = slash.location != NSNotFound;
      NSXMLElement *c = Element(@"testcase", @{ @"name": suite ? [r[@"test"] substringFromIndex:NSMaxRange(slash)] : r[@"test"],
                                                @"classname": suite ? [NSString stringWithFormat:@"%@.%@", target, [r[@"test"] substringToIndex:slash.location]] : target,
                                                @"time": r[@"duration"] ?: @0 }, nil);
      NSArray *issues = r[@"issues"];
      if (Failed(r)) {
        failed++;
        for (NSDictionary *i in issues) {
          [c addChild:Element(@"failure", @{ @"message": i[@"message"], @"type": r[@"status"] }, [Place(i) stringByAppendingString:i[@"detail"] ?: i[@"message"]])];
        }
      } else if ([r[@"status"] isEqual:@"skipped"]) {
        skipped++;
        [c addChild:Element(@"skipped", @{ @"message": [issues.firstObject objectForKey:@"message"] ?: @"" }, nil)];
      }
      if ([r[@"output"] length]) {
        [c addChild:Element(@"system-out", @{}, r[@"output"])];
      }
      [cases addObject:c];
    }
    NSXMLElement *s = Element(@"testsuite", @{ @"name": target, @"tests": @(results.count), @"failures": @(failed), @"errors": @0, @"skipped": @(skipped),
                                               @"time": [results valueForKeyPath:@"@sum.duration"] }, nil);
    s.children = cases;
    [root addChild:s];
  }
  NSXMLDocument *doc = [NSXMLDocument documentWithRootElement:root];
  doc.version = @"1.0";
  doc.characterEncoding = @"UTF-8";
  return [doc XMLDataWithOptions:NSXMLNodePrettyPrint];
}
@end

// The tests of `target` that --only and --skip leave, as it calls them (Suite/test): NO if --only leaves none.
static BOOL Select(TestTarget *target, NSArray<NSString *> *only, NSArray<NSString *> *skip, NSArray<NSString *> *names) {
  NSString *prefix = [target.name stringByAppendingString:@"/"];
  NSMutableArray *skipped = [NSMutableArray arrayWithArray:target.skip ?: @[]], *wanted = [NSMutableArray array];
  for (NSString *s in skip) {
    if ([s isEqualToString:target.name]) {
      return NO;
    }
    [skipped addObject:s];   // a suite may be called what its target is
    if ([s hasPrefix:prefix]) {
      [skipped addObject:[s substringFromIndex:prefix.length]];
    }
  }
  target.skip = skipped;
  if (!only) {
    return YES;
  }
  for (NSString *o in only) {
    NSString *first = o.pathComponents.firstObject;
    if ([o isEqualToString:target.name]) {
      return YES;
    }
    if ([o hasPrefix:prefix]) {
      [wanted addObjectsFromArray:@[ o, [o substringFromIndex:prefix.length] ]];
    } else if (![names containsObject:first]) {
      [wanted addObject:o];
    }
  }
  target.only = wanted;
  return wanted.count > 0;
}

// Without those whose binary shows that they have none of the tests in --only. A name that is no type in any of them may be
// something else, such as a test outside of a suite: then all stay.
static NSArray<TestTarget *> *Narrowed(NSArray<TestTarget *> *targets, NSArray<NSString *> *only, NSArray<NSString *> *names) {
  NSMutableIndexSet *left = [NSMutableIndexSet indexSet];
  for (NSString *o in only) {
    NSString *first = o.pathComponents.firstObject;
    BOOL named = [names containsObject:first];
    __block BOOL known = named;
    dispatch_apply(targets.count, DISPATCH_APPLY_AUTO, ^(size_t i) {
      BOOL lacks = named ? ![targets[i].name isEqualToString:first] : [targets[i] surelyLacksSuite:first];
      BOOL type = !named && !lacks && [targets[i] namesType:first];
      @synchronized(left) {
        known = known || type;
        if (!lacks) {
          [left addIndex:i];
        }
      }
    });
    if (!known) {
      return targets;
    }
  }
  return [targets objectsAtIndexes:left];
}

static int Test(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSString *err = nil;
  NSMutableDictionary *variables = [NSMutableDictionary dictionary];
  if (o[@"clock"] && ![o[@"clock"] isEqual:@"jump"]) {
    err = @"--clock takes jump here: nothing would let time pass on another clock";
  }
  if (!err && o[@"record"] && !o[@"replay"]) {   // the app starts anew for each test, and with it a plain recording
    err = @"--record goes with --replay of the same file here";
  }
  if (!err && o[@"since"] && !o[@"coverage"]) {
    err = @"--since goes with --coverage";
  }
  err = err ?: DeterminismVariables(o, variables);
  NSInteger jobs = o[@"jobs"] ? [o[@"jobs"] integerValue] : 1;
  err = err ?: jobs < 1 ? @"--jobs takes a number from 1" : nil;
  if (err) {
    return FailWith(Error(@"usage", @"%@", err), nil);
  }
  if (o[@"attachments"]) {
    NSError *error = nil;
    o[@"attachments"] = AbsolutePath(o[@"attachments"]);
    if (![NSFileManager.defaultManager createDirectoryAtPath:o[@"attachments"] withIntermediateDirectories:YES attributes:nil error:&error]) {
      return Fail(@"%@", error.localizedDescription);
    }
  }
  TestRun *run = [TestRun new];
  // Ctrl-C: SkyRoom ends the tests' processes when we're gone
  signal(SIGINT, SIG_IGN);
  signal(SIGTERM, SIG_IGN);
  NSMutableArray *sources = [NSMutableArray array];
  for (NSNumber *sig in @[ @(SIGINT), @(SIGTERM) ]) {
    dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, sig.intValue, 0, dispatch_get_global_queue(0, 0));
    dispatch_source_set_event_handler(source, ^{
      [run cleanUp];
      _exit(128 + sig.intValue);
    });
    dispatch_resume(source);
    [sources addObject:source];
  }
  NSArray<TestTarget *> *all = [run targetsAt:AbsolutePath(rest[0]) app:o[@"app"] ? AbsolutePath(o[@"app"]) : nil error:&err];
  if (!all) {
    [run cleanUp];
    return Fail(@"%@", err);
  }
  NSArray *names = [all valueForKey:@"name"];
  NSMutableArray *targets = [NSMutableArray array];
  for (TestTarget *t in all) {
    if (Select(t, o[@"only"], o[@"skip"], names)) {
      [targets addObject:t];
    }
  }
  if (o[@"coverage"] && !o[@"list"]) {
    run.covered = CoveredBinaries(all);
    NSString *why = nil;
    run.changed = ChangedLines(o[@"since"], &why);
    err = !run.covered.count ? @"this build doesn't count which lines run. Build it with -enableCodeCoverage YES" : o[@"since"] ? why : nil;
    if (err) {
      [run cleanUp];
      return Fail(@"%@", err);
    }
    if (!run.changed) {
      fprintf(stderr, "skyroom: git can't tell what has changed, so --coverage is about all files here: %s\n", why.UTF8String);
    }
  }
  run.options = o;
  run.variables = variables;
  run.appArguments = o[@"arguments"] ?: @[];
  run.timeout = o[@"timeout"] ? [o[@"timeout"] doubleValue] : 120;
  run.verbose = o[@"verbose"] != nil;
  run.list = o[@"list"] != nil;
  NSMutableArray *profiles = o[@"profile"] ?: [NSMutableArray arrayWithObject:@"test"];
  if (run.list) {
    jobs = 1;
    profiles = [NSMutableArray arrayWithObject:profiles[0]];
  }
  NSMutableArray *named = [NSMutableArray array];
  for (NSInteger i = profiles.count; i < jobs; i++) {
    [named addObject:[NSString stringWithFormat:@"%@-%ld", profiles[0], (long)i + 1]];
  }
  int status = [run run:o[@"only"] && targets.count > 1 ? Narrowed(targets, o[@"only"], names) : targets profiles:[profiles arrayByAddingObjectsFromArray:named] named:named];
  [run cleanUp];
  return status;
}
const Command TestCommand = {
  .name = @"test",
  .does = @"run XCTest, Swift Testing and UI tests",
  .synopsis = @"[options] <App.app | Tests.xctest | file.xctestrun> [-- args...]",
  .help = @"Run a project's XCTest and Swift Testing tests, in the app that hosts them or on their own, without a booted simulator; exits 1 if any fails. xcodebuild build-for-testing makes what it takes. With --json: a line of JSON for each test, and one for the whole run.",
  .options = OPTIONS({ @"-o, --only", @"<test>", @"only", @"only these: Target, Suite, Suite/test or Target/Suite/test (repeatable)", kRepeated },
                     { @"--skip", @"<test>", @"skip", @"all but these (repeatable)", kRepeated },
                     { @"--list", nil, @"list", @"print the tests instead of running them" },
                     { @"-j, --jobs", @"<n>", @"jobs", @"divide each target's tests among n processes, each with a profile of its own, deleted afterwards", kNumber },
                     { @"-p, --profile", @"<name>", @"profile", @"run in this data container (default: test). Repeated: one process for each", kRepeated },
                     { @"--timeout", @"<s>", @"timeout", @"stop a test that takes longer (default: 120, 0: never)", kNumber },
                     { @"--serial", nil, @"serial", @"Swift Testing: one test at a time" },
                     { @"--app", @"<App.app>", @"app", @"the app that UI tests test, when given their runner app" },
                     { @"-d, --device", @"<name>", @"device", @"as in skyroom run" },
                     { @"-r, --runtime", @"<spec>", @"runtime", @"as in skyroom run" },
                     { @"--sandbox", nil, @"sandbox", @"keep the tests and their app out of the Mac's files, as skyroom run does" },
                     { @"--clock", @"jump", @"clock", @"skip the time in which the tests and the app only wait" },
                     { @"--replay", @"<file.har>", @"replay", @"answer the HTTP requests from a recording" },
                     { @"--record", @"<file.har>", @"record", @"with --replay of the same file: the requests it doesn't have yet come from the network and are added" },
                     { @"--window", nil, @"window", @"show the app, with sound" },
                     { @"--coverage", nil, @"coverage", @"print the lines that differ from the last commit and that no test ran; without git, how many of each file ran. Takes a build with -enableCodeCoverage YES" },
                     { @"--since", @"<commit>", @"since", @"with --coverage: also what the branch has committed since it left this one, such as origin/main" },
                     { @"--junit", @"<file.xml>", @"junit", @"write a JUnit report too" },
                     { @"--attachments", @"<folder>", @"attachments", @"keep what the tests attach, such as screenshots; --json gives each one's name and path" },
                     { @"-v, --verbose", nil, @"verbose", @"print what the tests and the app print, also of tests that pass; with --json on stderr" },
                     { @"--", @"args...", @"arguments", @"the app's arguments", kRest }),
  .least = 1,
  .most = 1,
  .run = Test,
};
