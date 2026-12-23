// client.m — see client.h.
#import "client.h"
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <spawn.h>
#include <sys/file.h>

extern char **environ;

int Fail(NSString *fmt, ...) {
  va_list ap;
  va_start(ap, fmt);
  NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
  va_end(ap);
  fprintf(stderr, "simrun: %s\n", s.UTF8String);
  return 1;
}
void Print(NSString *s) {
  fputs(s.UTF8String, stdout);
  fputc('\n', stdout);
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

// Our SimRun.app: the bundle we live in (Contents/Helpers/simrun), else build/SimRun.app next to build/bin/simrun.
// nil if there is neither.
NSString *OwnApp(void) {
  char exe[PATH_MAX], real[PATH_MAX];
  uint32_t len = sizeof exe;
  _NSGetExecutablePath(exe, &len);
  if (!realpath(exe, real)) {
    strlcpy(real, exe, sizeof real);
  }
  NSString *dir = @(dirname(real));
  for (NSString *rel in @[ @"../..", @"../SimRun.app" ]) {
    NSString *app = [dir stringByAppendingPathComponent:rel].stringByStandardizingPath;
    if (access([app stringByAppendingPathComponent:@"Contents/MacOS/SimRun"].fileSystemRepresentation, X_OK) == 0) {
      return app;
    }
  }
  return nil;
}

// The SimRun.app executable: $SIMRUN_SERVER, else our SimRun.app's.
static int FindServer(char *server, size_t n) {
  const char *o = getenv("SIMRUN_SERVER");
  if (o) {
    snprintf(server, n, "%s", o);
    return access(server, X_OK);
  }
  NSString *app = OwnApp();
  if (!app) {
    return -1;
  }
  snprintf(server, n, "%s/Contents/MacOS/SimRun", app.fileSystemRepresentation);
  return 0;
}

// libSystem (libquarantine): the child is responsible for itself, not the app that ran us
extern int responsibility_spawnattrs_setdisclaim(posix_spawnattr_t *attrs, int disclaim);

// Start `SimRun --serve` as a detached session leader, logging to ~/Library/Logs/SimRun/simrund.log. It gets our
// environment (SIMRUN_RUNTIME_ROOT, SIMRUN_DATA, SIMRUND_IDLE... apply to it). It is responsible for itself, as when
// it is opened from Finder: macOS asks for (and keeps) privacy permissions, the microphone's and others, for SimRun
// and its apps, not for the terminal that ran simrun.
static int StartServer(void) {
  char server[PATH_MAX];
  if (FindServer(server, sizeof server)) {
    Fail(@"SimRun.app not found (set SIMRUN_SERVER)");
    return -1;
  }
  char log[1024];
  simrund_log_path(log, sizeof log);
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
    if (strncmp(environ[i], "DYLD_INSERT_LIBRARIES=", 22)) {
      env[k++] = environ[i];
    }
  }
  char *argv[] = { server, "--serve", NULL };
  pid_t pid;
  int r = posix_spawn(&pid, server, &fa, &at, argv, env);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&at);
  free(env);
  if (r) {
    Fail(@"cannot start %s: %s", server, strerror(r));
    return -1;
  }
  return 0;
}

// A connection to SimRun; if `start`, starts it when it isn't running. -1 if it can't be reached.
int Connect(BOOL start) {
  char path[1024];
  simrund_socket_path(path, sizeof path);
  int s = TryConnect(path);
  if (s >= 0 || !start) {
    return s;
  }
  // serialize server start-up between concurrent clients
  char lockp[1100];
  snprintf(lockp, sizeof lockp, "%s.lock", path);
  int lk = open(lockp, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
  if (lk >= 0) {
    flock(lk, LOCK_EX);
  }
  s = TryConnect(path);
  if (s < 0 && StartServer() == 0) {
    for (int i = 0; i < 200 && (s = TryConnect(path)) < 0; i++) {
      usleep(25000);
    }
  }
  if (lk >= 0) {
    flock(lk, LOCK_UN);
    close(lk);
  }
  if (s < 0) {
    Fail(@"cannot reach SimRun at %s (see ~/Library/Logs/SimRun/simrund.log)", path);
  }
  return s;
}

// Sends one request and returns the reply; nil (after saying why) if SimRun isn't running (and `start` is NO), the
// connection failed, or the reply is an error.
NSDictionary *Request(NSDictionary *req, BOOL start) {
  int s = Connect(start);
  if (s < 0) {
    if (!start) {
      Fail(@"SimRun isn't running");
    }
    return nil;
  }
  NSDictionary *reply = nil;
  if (simrund_send(s, (__bridge CFDictionaryRef)req, NULL, 0) == 0) {
    reply = CFBridgingRelease(simrund_recv(s, NULL, NULL));
  }
  close(s);
  if (!reply) {
    Fail(@"lost connection to SimRun");
    return nil;
  }
  if ([reply[@"error"] isKindOfClass:NSString.class]) {
    Fail(@"%@", reply[@"error"]);
    return nil;
  }
  return reply;
}

// ---------------------------------------------------------------- arguments
// Splits `args` into options (taking a value each, but for the `flags` among `names`' keys, which are set to @YES; the
// `lists` ones may be repeated, their values collected in an array) and positional arguments. Stops at the first
// positional argument when `stopAtPositional` (run: the rest are the app's). Returns an error message or nil.
NSString *ParseOptions(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                              NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional) {
  for (NSUInteger i = 0; i < args.count; i++) {
    NSString *a = args[i];
    if ([a isEqualToString:@"--"]) {
      [positional addObjectsFromArray:[args subarrayWithRange:NSMakeRange(i + 1, args.count - i - 1)]];
      break;
    }
    if (![a hasPrefix:@"-"] || a.length == 1) {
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
    if ([lists containsObject:a]) {
      if (!options[key]) {
        options[key] = [NSMutableArray array];
      }
      [options[key] addObject:value];
    }
    else {
      options[key] = value;
    }
  }
  return nil;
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
