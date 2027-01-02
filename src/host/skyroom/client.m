// client.m — see client.h.
#import "client.h"
#import "running/running.h"
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <libproc.h>
#include <limits.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/wait.h>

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
  return error[@"log"] && !error[@"pid"] && !quit ? LogTail(error[@"log"], 40, NULL) : nil;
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

// The SkyRoom whose skyroom handed this command over to ours (FollowServer), or nil. What we start doesn't get it.
static const char kCalled[] = "SKYROOM_CALLED";
static NSString *Called(void) {
  static NSString *app;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    const char *called = getenv(kCalled);
    app = called ? @(called) : nil;
    unsetenv(kCalled);
  });
  return app;
}

// What keeps a server that is to be replaced: "until …".
static NSString *UntilItEnds(void) {
  NSMutableArray<NSString *> *apps = [NSMutableArray array];
  for (NSDictionary *i in Request(@{ @"action": @"list" }, NO)[@"instances"]) {
    [apps addObject:[NSString stringWithFormat:@"%@ (pid %@, profile %@)", i[@"title"], i[@"pid"], i[@"profile"] ?: @"default"]];
  }
  return apps.count ? [NSString stringWithFormat:@"until these have quit: %@", [apps componentsJoinedByString:@", "]] : @"until its windows are closed and nothing starts in it";
}
NSString *HandedOver(void) {
  return Called() ? [NSString stringWithFormat:@"\nThis is the version that runs, %@, %@. Then the installed one takes over, %@, which the skill and skyroom help describe.", SROwnApp(), UntilItEnds(), Called()] : @"";
}

int FailWith(NSDictionary *error, NSDictionary *more) {
  NSString *code = error[@"code"] ?: @"failed";
  if ([@[ @"usage", @"ios_only" ] containsObject:code]) {
    NSMutableDictionary *told = [error mutableCopy];
    told[@"error"] = [error[@"error"] stringByAppendingString:HandedOver()];
    error = told;
  }
  if (gJSON) {
    NSMutableDictionary *e = [@{ @"code": code, @"message": error[@"error"] } mutableCopy];
    e[@"exit"] = error[@"exit"] ? ExitJSON(error[@"exit"]) : nil;
    e[@"log"] = error[@"log"];
    e[@"logTail"] = LastWords(error);
    e[@"lacks"] = error[@"lacks"];
    if (error[@"pid"]) {
      e[@"app"] = AppJSON(error);
    }
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:more ?: @{}];
    all[@"error"] = e;
    PrintJSON(all);
  } else {
    fflush(stdout);
    fprintf(stderr, "skyroom: %s\n", ErrorText(error).UTF8String);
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
  a[@"platform"] = i[@"platform"];
  a[@"device"] = i[@"device"];
  a[@"lacks"] = i[@"lacks"];
  a[@"log"] = i[@"log"];
  a[@"owner"] = i[@"owner"];
  a[@"folder"] = i[@"cwd"];
  a[@"runningSeconds"] = i[@"started"] ? @(lround(-[i[@"started"] timeIntervalSinceNow])) : nil;
  a[@"unusedSeconds"] = i[@"lastUsed"] ? @(lround(-[i[@"lastUsed"] timeIntervalSinceNow])) : nil;
  a[@"memory"] = i[@"memory"];
  a[@"launchMs"] = i[@"seconds"] ? @(lround([i[@"seconds"] doubleValue] * 1000)) : nil;
  return a;
}

// ---------------------------------------------------------------- reaching SkyRoom
static int TryConnect(const char *path) {
  struct sockaddr_un a;
  if (skyroomd_socket_addr(path, &a)) {
    exit(2);
  }
  int s = socket(AF_UNIX, SOCK_STREAM, 0);
  if (connect(s, (struct sockaddr *)&a, sizeof a) == 0) {
    return s;
  }
  close(s);
  return -1;
}

// ~/Library/Developer/<folder>/skyroomd.sock is the default socket of the kind with that folder (skyroomd_folder). A skyroom starts
// and replaces servers on that of its own kind and on any that is no kind's. On another kind's it only follows the server there.
static NSString *KindOfSocket(const char *path) {
  NSString *(^resolved)(NSString *) = ^(NSString *file) {
    return [NSURL fileURLWithPath:file].URLByStandardizingPath.URLByResolvingSymlinksInPath.path;
  };
  NSString *folder = resolved(@(path).stringByDeletingLastPathComponent), *all = resolved([@(skyroomd_home()) stringByAppendingPathComponent:@"Library/Developer"]);
  BOOL isDefault = ![@(path).lastPathComponent caseInsensitiveCompare:@"skyroomd.sock"] && ![folder.stringByDeletingLastPathComponent caseInsensitiveCompare:all];
  return isDefault ? folder.lastPathComponent : nil;
}
static NSDictionary *NotOurs(const char *path) {
  NSString *kind = KindOfSocket(path);
  return !kind || ![kind caseInsensitiveCompare:@(skyroomd_folder())] ? nil
      : Error(@"not_running", @"%@ isn't running, and this is the skyroom of another SkyRoom: start it with its own skyroom, or open that app", kind);
}

// The SkyRoom.app executable: $SKYROOM_SERVER, else our SkyRoom.app's.
static int FindServer(char *server, size_t n) {
  const char *o = getenv("SKYROOM_SERVER");
  if (o) {
    snprintf(server, n, "%s", o);
    return access(server, X_OK);
  }
  NSString *app = SROwnApp();
  if (!app) {
    return -1;
  }
  snprintf(server, n, "%s/Contents/MacOS/SkyRoom", app.fileSystemRepresentation);
  return 0;
}

NSDictionary *OpenInterface(BOOL front) {
  char server[PATH_MAX], path[1024];
  skyroomd_socket_path(path, sizeof path);
  NSDictionary *notOurs = NotOurs(path);
  if (notOurs) {
    return notOurs;
  }
  if (FindServer(server, sizeof server)) {
    return Error(@"failed", @"SkyRoom.app not found (set SKYROOM_SERVER)");
  }
  NSMutableArray *args = [@[ @"-n", SRAppOf(server) ] mutableCopy];
  NSMutableDictionary *environment = [NSMutableDictionary dictionary];
  for (NSString *name in @[ @"SKYROOMD_SOCKET", @"SKYROOM_DATA", @"SKYROOMD_LOG", @"SKYROOM_SERVER", @"SKYROOM_PUBLISH_HOME", @"SIMAPP_EXTRA_INSERT" ]) {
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
    return Error(@"failed", @"cannot open SkyRoom: %@", error.localizedDescription);
  }
  [open waitUntilExit];
  return open.terminationStatus ? Error(@"failed", @"cannot open %@", SRAppOf(server)) : nil;
}

// libSystem (libquarantine): the child is responsible for itself, not the app that ran us
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim);

static BOOL IsForServer(const char *variable) {
  const char *names[] = { "SKYROOM", "SIMNS_", "SIMAPP_", "SIMFB_", "GPUHOST_", "DEVELOPER_DIR=", "LLVM_PROFILE_FILE=", "HOME=", "PATH=", "TMPDIR=",
                          "USER=", "LOGNAME=", "SHELL=", "LANG=", "LC_", "TZ=" };
  for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
    if (!strncmp(variable, names[i], strlen(names[i]))) {
      return YES;
    }
  }
  return NO;
}

// Start `SkyRoom --serve` as a detached session leader, logging to ~/Library/Logs/SkyRoom/skyroomd.log. Its daemons and widgets
// inherit its environment, also in later runs of others, so it gets only what is for it. It is responsible for itself, as when
// it is opened from Finder: macOS asks for (and keeps) privacy permissions, the microphone's and others, for SkyRoom
// and its apps, not for the terminal that ran skyroom.
// It is never our child: what runs an agent may kill all it has seen among the agent's descendants when the session ends, and
// the apps of all others would go with it.
static NSDictionary *StartServer(void) {
  char server[PATH_MAX];
  if (FindServer(server, sizeof server)) {
    return Error(@"not_running", @"SkyRoom.app not found (set SKYROOM_SERVER)");
  }
  char log[1024];
  skyroomd_log_path(log, sizeof log);
  struct stat st;
  if (!stat(log, &st) && st.st_size > 10 << 20) {
    rename(log, [@(log) stringByAppendingString:@".old"].fileSystemRepresentation);
  }
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_addopen(&fa, 1, log, O_WRONLY | O_CREAT | O_APPEND, 0644);
  posix_spawn_file_actions_adddup2(&fa, 1, 2);
  posix_spawn_file_actions_addchdir_np(&fa, "/");   // as from Finder; ours may be a folder that macOS asks the user about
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
  int r, status;
  pid_t between = fork();
  if (between == 0) {
    _exit(posix_spawn(NULL, server, &fa, &at, argv, env));
  }
  if (between < 0) {
    r = errno;
  } else {
    r = waitpid(between, &status, 0) == between && WIFEXITED(status) ? WEXITSTATUS(status) : ECHILD;
  }
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&at);
  free(env);
  return r ? Error(@"not_running", @"cannot start %s: %s", server, strerror(r)) : nil;
}

int Connect(BOOL start, NSDictionary **err) {
  char path[1024];
  skyroomd_socket_path(path, sizeof path);
  int s = TryConnect(path);
  for (int i = 0; i < 800 && s < 0 && skyroomd_is_served(path); i++) {   // it is starting, or has its hands full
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
    *err = Error(@"not_running", @"SkyRoom isn't running: it quits after an hour without an app, and `skyroom run` starts it");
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
    skyroomd_log_path(log, sizeof log);
    *err = Error(@"not_running", @"cannot reach SkyRoom at %s (see %s)", path, log);
  }
  return s;
}

NSDictionary *Receive(int s) {
  return CFBridgingRelease(skyroomd_recv(s, NULL, NULL));
}

// Whether another file is at `path` than the one the process was started from there, as after a build.
static BOOL IsReplaced(pid_t pid, const char *path) {
  struct proc_regionwithpathinfo first;   // the program itself
  struct stat there;
  if (stat(path, &there) || proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, 0, &first, sizeof first) != sizeof first) {
    return NO;
  }
  uint64_t started = first.prp_vip.vip_vi.vi_stat.vst_ino;
  return started && started != there.st_ino;
}

static NSString *OtherSkyroom(void) {
  char path[1024], own[PATH_MAX], wanted[PATH_MAX], running[PATH_MAX];
  skyroomd_socket_path(path, sizeof path);
  if (FindServer(own, sizeof own) || !realpath(own, wanted)) {
    return nil;
  }
  int s = TryConnect(path);
  pid_t pid = 0;
  socklen_t size = sizeof pid;
  BOOL reached = s >= 0 && !getsockopt(s, SOL_LOCAL, LOCAL_PEERPID, &pid, &size), known = reached && proc_pidpath(pid, running, sizeof running) > 0;
  BOOL gone = reached && !known && errno == ENOENT, same = known && [SRAppOf(running) isEqualToString:SRAppOf(wanted)];
  BOOL replaced = !NotOurs(path) && (gone || (same && IsReplaced(pid, running)));
  NSString *theirs = known ? [SRAppOf(running) stringByAppendingPathComponent:@"Contents/Helpers/skyroom"] : nil;
  if (!replaced && (!known || same || proc_pidpath(getpid(), own, sizeof own) <= 0 || [theirs isEqualToString:@(own)])) {
    if (s >= 0) {
      close(s);
    }
    return nil;
  }
  NSString *name = known ? SRNameOf(SRAppOf(running)) : nil;
  BOOL otherKind = name && ![name isEqualToString:SRNameOf(SRAppOf(wanted))];
  if (otherKind) {
    setenv("SKYROOMD_SOCKET", path, 1);   // theirs has another default
  }
  if (NotOurs(path) || (otherKind && !KindOfSocket(path))) {
    close(s);
    return theirs;
  }
  struct timeval patience = { .tv_sec = 10 };
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
  skyroomd_send(s, (__bridge CFDictionaryRef) @{ @"action": @"retire" }, NULL, 0);
  NSDictionary *reply = Receive(s);
  close(s);
  if (!reply[@"error"]) {
    for (int i = 0; i < 400 && !kill(pid, 0); i++) {
      usleep(25000);
    }
    return nil;
  }
  if (replaced) {
    if (getenv("SKYROOM_ONLY_NEW") && gCommand && [@[ @"run", @"relaunch", @"test", @"capture" ] containsObject:gCommand->name]) {
      exit(FailWith(Error(@"in_use", @"SkyRoom was replaced while it ran, and %@ would use the old one %@. \"quit <pid>\" quits one app, \"stop\" all of them",
                          gCommand->name, UntilItEnds()), nil));
    }
    fprintf(stderr, "skyroom: SkyRoom was replaced while it ran. What ran before goes on, also for this command, %s\n", UntilItEnds().UTF8String);
    return nil;
  }
  setenv(kCalled, SRAppOf(wanted).fileSystemRepresentation, 1);
  return theirs;
}
void FollowServer(char **argv) {
  Called();   // before it is set for the next
  NSString *theirs = OtherSkyroom();
  if (theirs) {
    execv(theirs.fileSystemRepresentation, argv);
  }
}

// An app is given by a name, a bundle ID, a pid or its path, which contains "/" or names a local .app: SkyRoom has its own working
// directory, and a folder here may be called like an app.
static NSDictionary *WithAppPaths(NSDictionary *req) {
  NSMutableDictionary *out = [req mutableCopy];
  for (NSString *key in @[ @"app", @"instance" ]) {
    NSString *app = req[key];
    if ([app isKindOfClass:NSString.class] && ([app containsString:@"/"] || ([app.pathExtension isEqual:@"app"] && [NSFileManager.defaultManager fileExistsAtPath:app]))) {
      out[key] = AbsolutePath(app);
    }
  }
  return out;
}

NSDictionary *Converse(NSDictionary *req, BOOL start, double timeout, const int *fds, BOOL (^goesOn)(NSDictionary *message)) {
  NSDictionary *err = nil;
  int s = Connect(start, &err);
  if (s < 0) {
    return err;
  }
  if (timeout > 0) {
    struct timeval tv = { .tv_sec = (time_t)ceil(timeout) };
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
  }
  NSMutableDictionary *owned = [WithAppPaths(req) mutableCopy];
  owned[@"owner"] = req[@"owner"] ?: SROwnerOf(getppid()) ?: @"";
  BOOL more = !skyroomd_send(s, (__bridge CFDictionaryRef)owned, fds, fds ? 3 : 0);
  NSDictionary *message = nil;
  while (more) {
    errno = 0;
    message = Receive(s);
    if (!message && errno == EAGAIN) {
      message = Error(@"timeout", @"SkyRoom hasn't answered for %.0f s", ceil(timeout));
    }
    more = message && goesOn(message) && !message[@"error"];
  }
  close(s);
  return message;
}
NSDictionary *Ask(NSDictionary *req, BOOL start, double timeout, void (^progress)(NSDictionary *message)) {
  return Converse(req, start, timeout, NULL, ^BOOL(NSDictionary *message) {
    BOOL more = progress && (message[@"log"] || message[@"warning"] || message[@"snapshot"]) && message.count == 1;
    if (more) {
      progress(message);
    }
    return more;
  }) ?: Error(@"not_running", @"lost connection to SkyRoom");
}
NSDictionary *Request(NSDictionary *req, BOOL start) {
  return Ask(req, start, 60, nil);
}
void AskForRuntime(NSMutableDictionary *request, NSDictionary *options) {
  request[@"runtime"] = options[@"runtime"];
  request[@"defaultRuntime"] = @(getenv("SKYROOM_RUNTIME_ROOT") ?: "");   // the server may have been started with another
}
NSMutableDictionary *About(NSString *action, NSString *app, NSDictionary *options) {
  NSMutableDictionary *req = [@{ @"action": action, @"instance": app } mutableCopy];
  req[@"profile"] = options[@"profile"];
  return req;
}

// ---------------------------------------------------------------- arguments
double NumberFrom(NSString *s) {
  NSScanner *scanner = [NSScanner scannerWithString:s];
  double d;
  return [scanner scanDouble:&d] && scanner.atEnd ? d : NAN;
}

NSData *Input(NSString *file) {
  // Foundation's reading of a whole file refuses a pipe such as the shell's <(...)
  NSFileHandle *from = [file isEqual:@"-"] ? NSFileHandle.fileHandleWithStandardInput : [NSFileHandle fileHandleForReadingAtPath:file];
  return [from readDataToEndOfFileAndReturnError:nil];
}

NSString *AbsolutePath(NSString *p) {
  char real[PATH_MAX];
  if (p.length && realpath(p.fileSystemRepresentation, real)) {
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
