// client.m — see client.h.
#import "client.h"
#import "running/running.h"
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <libproc.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <sys/file.h>

extern char **environ;

// ---------------------------------------------------------------- printing
BOOL gJSON;

void Print(NSString *s) {
  fputs(s.UTF8String, stdout);
  fputc('\n', stdout);
}
void PrintJSON(id object) {
  NSJSONWritingOptions o = NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes | NSJSONWritingFragmentsAllowed;
  NSData *d = [NSJSONSerialization dataWithJSONObject:object options:o error:nil];
  Print([[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding]);
  fflush(stdout);
}

NSDictionary *Error(NSString *code, NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  return @{ @"error": s, @"code": code };
}
int Fail(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  return FailWith(Error(@"failed", @"%@", s), nil);
}

// The log of an app that is gone; one that is still running has a pid, and its log can be read any time.
static NSArray<NSString *> *LastWords(NSDictionary *error) {
  BOOL quit = [error[@"exit"][@"reason"] hasPrefix:@"was quit"];
  return error[@"log"] && !error[@"pid"] && !quit ? LogTail(error[@"log"], 40) : nil;
}
NSString *ErrorText(NSDictionary *error) {
  NSMutableString *s = [error[@"error"] mutableCopy];
  if (error[@"exit"]) {
    [s appendString:CrashText(error[@"exit"])];
  }
  NSArray *tail = LastWords(error);
  if (tail.count) {
    [s appendFormat:@"\nThe end of its log (%@):\n%@", error[@"log"], [tail componentsJoinedByString:@"\n"]];
  } else if (error[@"log"]) {
    [s appendFormat:@"\nIts log: %@", error[@"log"]];
  }
  return s;
}

int FailWith(NSDictionary *error, NSDictionary *more) {
  NSString *code = error[@"code"] ?: @"failed";
  if (gJSON) {
    NSMutableDictionary *e = [@{ @"code": code, @"message": error[@"error"] } mutableCopy];
    e[@"exit"] = error[@"exit"] ? ExitJSON(error[@"exit"]) : nil;
    e[@"log"] = error[@"log"];
    e[@"logTail"] = LastWords(error);
    if (error[@"pid"]) {
      e[@"app"] = AppJSON(error);
    }
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:more ?: @{}];
    all[@"error"] = e;
    PrintJSON(all);
  } else {
    fflush(stdout);
    fprintf(stderr, "simrun: %s\n", ErrorText(error).UTF8String);
  }
  NSDictionary *statuses = @{ @"usage": @(kUsage), @"not_running": @(kNotRunning), @"no_such_app": @(kNoSuchApp), @"ambiguous_app": @(kNoSuchApp),
                              @"timeout": @(kTimedOut), @"app_exited": @(kAppExited), @"launch_failed": @(kNotLaunched), @"already_running": @(kNotLaunched),
                              @"needs_relaunch": @(kNeedsRelaunch) };
  return [statuses[code] ?: @(kFailed) intValue];
}

NSDictionary *AppJSON(NSDictionary *i) {
  NSMutableDictionary *a = [@{ @"pid": i[@"pid"], @"name": i[@"title"], @"executable": i[@"executable"], @"profile": i[@"profile"] ?: @"default",
                               @"runtime": i[@"runtime"], @"ready": @([i[@"ready"] boolValue]), @"headless": @([i[@"headless"] boolValue]) } mutableCopy];
  a[@"suspended"] = i[@"suspended"];
  a[@"path"] = i[@"app"];
  a[@"bundleID"] = i[@"bundleID"];
  a[@"device"] = i[@"device"];
  a[@"log"] = i[@"log"];
  a[@"owner"] = i[@"owner"];
  a[@"folder"] = i[@"cwd"];
  a[@"runningSeconds"] = i[@"started"] ? @(lround(-[i[@"started"] timeIntervalSinceNow])) : nil;
  a[@"unusedSeconds"] = i[@"lastUsed"] ? @(lround(-[i[@"lastUsed"] timeIntervalSinceNow])) : nil;
  a[@"memory"] = i[@"memory"];
  a[@"launchMs"] = i[@"seconds"] ? @(lround([i[@"seconds"] doubleValue] * 1000)) : nil;
  return a;
}

// ---------------------------------------------------------------- reaching SimRun
static int TryConnect(const char *path) {
  struct sockaddr_un a;
  if (simrund_socket_addr(path, &a)) {
    exit(2);
  }
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  if (connect(s, (struct sockaddr *)&a, sizeof a) == 0) {
    return s;
  }
  close(s);
  return -1;
}

// ~/Library/Developer/<folder>/simrund.sock is the default socket of the kind with that folder (simrund_folder). A simrun starts
// and replaces servers on that of its own kind and on any that is no kind's. On another kind's it only follows the server there.
static NSString *KindOfSocket(const char *path) {
  NSString *(^resolved)(NSString *) = ^(NSString *file) {
    return [NSURL fileURLWithPath:file].URLByStandardizingPath.URLByResolvingSymlinksInPath.path;
  };
  NSString *folder = resolved(@(path).stringByDeletingLastPathComponent), *all = resolved([@(simrund_home()) stringByAppendingPathComponent:@"Library/Developer"]);
  BOOL isDefault = ![@(path).lastPathComponent caseInsensitiveCompare:@"simrund.sock"] && ![folder.stringByDeletingLastPathComponent caseInsensitiveCompare:all];
  return isDefault ? folder.lastPathComponent : nil;
}
static NSDictionary *NotOurs(const char *path) {
  NSString *kind = KindOfSocket(path);
  return !kind || ![kind caseInsensitiveCompare:@(simrund_folder())] ? nil
      : Error(@"not_running", @"%@ isn't running, and this is the simrun of another SimRun: start it with its own simrun, or open that app", kind);
}

// The SimRun.app executable: $SIMRUN_SERVER, else our SimRun.app's.
static int FindServer(char *server, size_t n) {
  const char *o = getenv("SIMRUN_SERVER");
  if (o) {
    snprintf(server, n, "%s", o);
    return access(server, X_OK);
  }
  NSString *app = SROwnApp();
  if (!app) {
    return -1;
  }
  snprintf(server, n, "%s/Contents/MacOS/SimRun", app.fileSystemRepresentation);
  return 0;
}

NSDictionary *OpenInterface(BOOL front) {
  char server[PATH_MAX], path[1024];
  simrund_socket_path(path, sizeof path);
  NSDictionary *notOurs = NotOurs(path);
  if (notOurs) {
    return notOurs;
  }
  if (FindServer(server, sizeof server)) {
    return Error(@"failed", @"SimRun.app not found (set SIMRUN_SERVER)");
  }
  NSMutableArray *args = [@[ @"-n", SRAppOf(server) ] mutableCopy];
  NSMutableDictionary *environment = [NSMutableDictionary dictionary];
  for (NSString *name in @[ @"SIMRUND_SOCKET", @"SIMRUN_DATA", @"SIMRUND_LOG", @"SIMRUN_SERVER", @"SIMRUN_PUBLISH_HOME", @"SIMAPP_EXTRA_INSERT" ]) {
    environment[name] = NSProcessInfo.processInfo.environment[name];
  }
  if (!front) {
    [args addObjectsFromArray:@[ @"-g", @"--args", @"--behind" ]];
  }
  NSTask *open = [NSTask new];
  open.executableURL = [NSURL fileURLWithPath:@"/usr/bin/open"];
  open.arguments = args;
  open.environment = environment;
  NSError *error = nil;
  if (![open launchAndReturnError:&error]) {
    return Error(@"failed", @"cannot open SimRun: %@", error.localizedDescription);
  }
  [open waitUntilExit];
  return open.terminationStatus ? Error(@"failed", @"cannot open %@", SRAppOf(server)) : nil;
}

// libSystem (libquarantine): the child is responsible for itself, not the app that ran us
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim);

static BOOL IsForServer(const char *variable) {
  const char *names[] = { "SIMRUN", "SIMNS_", "SIMAPP_", "SIMFB_", "GPUHOST_", "DEVELOPER_DIR=", "LLVM_PROFILE_FILE=", "HOME=", "PATH=", "TMPDIR=",
                          "USER=", "LOGNAME=", "SHELL=", "LANG=", "LC_", "TZ=" };
  for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
    if (!strncmp(variable, names[i], strlen(names[i]))) {
      return YES;
    }
  }
  return NO;
}

// Start `SimRun --serve` as a detached session leader, logging to ~/Library/Logs/SimRun/simrund.log. Its daemons, widgets and Watch
// apps inherit its environment, also in later runs of others, so it gets only what is for it. It is responsible for itself, as when
// it is opened from Finder: macOS asks for (and keeps) privacy permissions, the microphone's and others, for SimRun
// and its apps, not for the terminal that ran simrun.
static NSDictionary *StartServer(void) {
  char server[PATH_MAX];
  if (FindServer(server, sizeof server)) {
    return Error(@"not_running", @"SimRun.app not found (set SIMRUN_SERVER)");
  }
  char log[1024];
  simrund_log_path(log, sizeof log);
  struct stat st;
  if (!stat(log, &st) && st.st_size > 10 << 20) {
    rename(log, [@(log) stringByAppendingString:@".old"].fileSystemRepresentation);
  }
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_addopen(&fa, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0644);
  posix_spawn_file_actions_adddup2(&fa, 1, 2);
  posix_spawnattr_t at;
  posix_spawnattr_init(&at);
  posix_spawnattr_setflags(&at, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);   // nothing of ours but stdio
  responsibility_spawnattrs_setdisclaim(&at, 1);
  int ne = 0;
  while (environ[ne]) {
    ne++;
  }
  char **env = calloc(ne + 1, sizeof(char *));
  int k = 0;
  for (int i = 0; i < ne; i++) {
    if (IsForServer(environ[i])) {
      env[k++] = environ[i];
    }
  }
  char *argv[] = { server, "--serve", NULL };
  pid_t pid;
  int r = posix_spawn(&pid, server, &fa, &at, argv, env);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&at);
  free(env);
  return r ? Error(@"not_running", @"cannot start %s: %s", server, strerror(r)) : nil;
}

int Connect(BOOL start, NSDictionary **err) {
  char path[1024];
  simrund_socket_path(path, sizeof path);
  int s = TryConnect(path);
  for (int i = 0; i < 800 && s < 0 && simrund_is_served(path); i++) {   // it is starting, or has its hands full
    usleep(25000);
    s = TryConnect(path);
  }
  if (s >= 0) {
    return s;
  }
  *err = NotOurs(path);
  if (*err) {
    return -1;
  }
  if (!start) {
    *err = Error(@"not_running", @"SimRun isn't running: it quits after an hour without an app, and `simrun run` starts it");
    return -1;
  }
  // serialize server start-up between concurrent clients
  char lockp[1100];
  snprintf(lockp, sizeof lockp, "%s.lock", path);
  int lk = open(lockp, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  if (lk >= 0) {
    flock(lk, LOCK_EX);
  }
  s = TryConnect(path);
  *err = s < 0 ? StartServer() : nil;
  if (s < 0 && !*err) {
    for (int i = 0; i < 800 && (s = TryConnect(path)) < 0; i++) {   // 20 s: a loaded Mac takes a few
      usleep(25000);
    }
  }
  if (lk >= 0) {
    flock(lk, LOCK_UN);
    close(lk);
  }
  if (s < 0 && !*err) {
    char log[1024];
    simrund_log_path(log, sizeof log);
    *err = Error(@"not_running", @"cannot reach SimRun at %s (see %s)", path, log);
  }
  return s;
}

static NSString *OtherSimrun(void) {
  char path[1024], own[PATH_MAX], wanted[PATH_MAX], running[PATH_MAX];
  simrund_socket_path(path, sizeof path);
  if (FindServer(own, sizeof own) || !realpath(own, wanted)) {
    return nil;
  }
  int s = TryConnect(path);
  pid_t pid = 0;
  socklen_t size = sizeof pid;
  BOOL known = s >= 0 && !getsockopt(s, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) && proc_pidpath(pid, running, sizeof running) > 0;
  NSString *theirs = known ? [SRAppOf(running) stringByAppendingPathComponent:@"Contents/Helpers/simrun"] : nil;
  if (!known || [SRAppOf(running) isEqualToString:SRAppOf(wanted)] || proc_pidpath(getpid(), own, sizeof own) <= 0 || [theirs isEqualToString:@(own)]) {
    if (s >= 0) {
      close(s);
    }
    return nil;
  }
  NSString *name = SRNameOf(SRAppOf(running));
  BOOL otherKind = name && ![name isEqualToString:SRNameOf(SRAppOf(wanted))];
  if (otherKind) {
    setenv("SIMRUND_SOCKET", path, 1);   // theirs has another default
  }
  if (NotOurs(path) || (otherKind && !KindOfSocket(path))) {
    close(s);
    return theirs;
  }
  struct timeval patience = { .tv_sec = 10 };
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
  simrund_send(s, (__bridge CFDictionaryRef) @{ @"action": @"retire" }, NULL, 0);
  NSDictionary *reply = CFBridgingRelease(simrund_recv(s, NULL, NULL));
  close(s);
  if (!reply[@"error"]) {
    for (int i = 0; i < 400 && !kill(pid, 0); i++) {
      usleep(25000);
    }
    return nil;
  }
  return theirs;
}
void FollowServer(char **argv) {
  NSString *theirs = OtherSimrun();
  if (theirs) {
    execv(theirs.fileSystemRepresentation, argv);
  }
}

// An app is given by a name, a bundle ID, a pid or its path, which contains "/" or names a local .app: SimRun has its own working
// directory, and a folder here may be called like an app.
NSDictionary *WithAppPaths(NSDictionary *req) {
  NSMutableDictionary *out = [req mutableCopy];
  for (NSString *key in @[ @"app", @"instance" ]) {
    NSString *app = req[key];
    if ([app isKindOfClass:NSString.class] && ([app containsString:@"/"] || ([app.pathExtension isEqual:@"app"] && [NSFileManager.defaultManager fileExistsAtPath:app]))) {
      out[key] = AbsolutePath(app);
    }
  }
  return out;
}

NSDictionary *Ask(NSDictionary *req, BOOL start, double timeout, void (^progress)(NSDictionary *message), void (^opened)(int sock)) {
  NSDictionary *err = nil;
  int s = Connect(start, &err);
  if (s < 0) {
    return err;
  }
  if (timeout > 0) {
    struct timeval tv = { .tv_sec = (time_t)ceil(timeout) };
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  }
  if (opened) {
    opened(s);
  }
  NSDictionary *last = nil;
  NSMutableDictionary *owned = [WithAppPaths(req) mutableCopy];
  owned[@"owner"] = req[@"owner"] ?: SROwnerOf(getppid()) ?: @"";
  if (simrund_send(s, (__bridge CFDictionaryRef)owned, NULL, 0)) {
    last = Error(@"not_running", @"lost connection to SimRun");
  }
  while (!last) {
    errno = 0;
    NSDictionary *msg = CFBridgingRelease(simrund_recv(s, NULL, NULL));
    if (!msg) {
      last = errno == EAGAIN ? Error(@"timeout", @"SimRun hasn't answered for %.0f s", ceil(timeout)) : Error(@"not_running", @"lost connection to SimRun");
    } else if (progress && (msg[@"log"] || msg[@"warning"] || msg[@"snapshot"]) && msg.count == 1) {
      progress(msg);
    } else {
      last = msg;
    }
  }
  if (opened) {
    opened(-1);
  }
  close(s);
  return last;
}
NSDictionary *Request(NSDictionary *req, BOOL start) {
  return Ask(req, start, 60, nil, nil);
}

// ---------------------------------------------------------------- arguments
double NumberFrom(NSString *s) {
  NSScanner *scanner = [NSScanner scannerWithString:s];
  double d;
  return [scanner scanDouble:&d] && scanner.atEnd ? d : NAN;
}

// Splits `args` into options (taking a value each, but for the `flags` among `names`' keys, which are set to @YES; the
// `lists` ones may be repeated, their values collected in an array) and positional arguments. Stops at the first
// positional argument when `stopAtPositional` (run: the rest are the app's). Returns an error message or nil.
static NSString *Split(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                       NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional) {
  for (NSUInteger i = 0; i < args.count; i++) {
    NSString *a = args[i];
    if ([a isEqualToString:@"--"]) {
      [positional addObjectsFromArray:[args subarrayWithRange:NSMakeRange(i + 1, args.count - i - 1)]];
      break;
    }
    if ([a isEqualToString:@"--json"]) {   // every command takes it
      gJSON = YES;
      continue;
    }
    if (![a hasPrefix:@"-"] || a.length == 1 || isdigit([a characterAtIndex:1])) {   // -33.86,151.21 is a place
      if (stopAtPositional) {
        [positional addObjectsFromArray:[args subarrayWithRange:NSMakeRange(i, args.count - i)]];
        break;
      }
      [positional addObject:a];
      continue;
    }
    NSString *value = nil;
    NSRange eq = [a rangeOfString:@"="];
    if ([a hasPrefix:@"--"] && eq.location != NSNotFound) {
      value = [a substringFromIndex:NSMaxRange(eq)];
      a = [a substringToIndex:eq.location];
    }
    NSString *key = names[a];
    if (!key) {
      return [NSString stringWithFormat:@"unknown option %@", a];
    }
    if ([flags containsObject:a]) {
      if (value) {
        return [NSString stringWithFormat:@"%@ takes no value", a];
      }
      options[key] = @YES;
      continue;
    }
    if (!value) {
      if (i + 1 >= args.count) {
        return [NSString stringWithFormat:@"%@ needs a value", a];
      }
      value = args[++i];
    }
    if ([@[ @"timeout", @"lines", @"jobs", @"scale", @"limit", @"speed", @"expireAfter" ] containsObject:key] && !(NumberFrom(value) >= 0)) {
      return [NSString stringWithFormat:@"%@ takes a number, not %@", a, value];
    }
    if ([lists containsObject:a]) {
      if (!options[key]) {
        options[key] = [NSMutableArray array];
      }
      [options[key] addObject:value];
    } else {
      options[key] = value;
    }
  }
  return nil;
}
NSString *ParseOptions(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                       NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional) {
  NSString *problem = Split(args, names, flags, lists, stopAtPositional, options, positional);
  gJSON = gJSON || (problem && [args containsObject:@"--json"]);   // it may come after what is wrong
  return problem;
}

BOOL Parse(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSArray<NSString *> *flags, NSUInteger least,
           NSUInteger most, NSMutableDictionary *options, NSMutableArray *positional) {
  NSMutableArray *rest = positional ?: [NSMutableArray array];
  NSString *err = ParseOptions(args, names, [NSSet setWithArray:flags ?: @[]], nil, NO, options ?: [NSMutableDictionary dictionary], rest);
  if (err) {
    FailWith(Error(@"usage", @"%@", err), nil);
    return NO;
  }
  if (rest.count < least || rest.count > most) {
    Usage();
    return NO;
  }
  return YES;
}

NSString *AbsolutePath(NSString *p) {
  char real[PATH_MAX];
  if (realpath(p.fileSystemRepresentation, real)) {
    return @(real);
  }
  return p.absolutePath ? p : [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:p];
}

// Rows of columns, left-aligned, two spaces apart.
void PrintTable(NSArray<NSArray<NSString *> *> *rows) {
  NSMutableArray<NSNumber *> *widths = [NSMutableArray array];
  for (NSArray *row in rows) {
    for (NSUInteger c = 0; c < row.count; c++) {
      NSUInteger w = [row[c] length];
      if (c >= widths.count) {
        [widths addObject:@(w)];
      } else if (w > widths[c].unsignedIntegerValue) {
        widths[c] = @(w);
      }
    }
  }
  for (NSArray<NSString *> *row in rows) {
    NSMutableString *line = [NSMutableString string];
    for (NSUInteger c = 0; c < row.count; c++) {
      [line appendString:row[c]];
      if (c + 1 < row.count) {
        for (NSUInteger k = row[c].length; k < widths[c].unsignedIntegerValue + 2; k++) {
          [line appendString:@" "];
        }
      }
    }
    Print(line);
  }
}
