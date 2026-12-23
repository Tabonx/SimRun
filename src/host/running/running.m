// running.m — see running.h.
#import "running.h"
#include <libproc.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include "simrund_proto.h"

// ---------------------------------------------------------------- processes
typedef struct {
  pid_t pid, ppid;
  time_t started;
  uint64_t memory;
} Process;

static uint64_t Memory(pid_t pid) {   // as Activity Monitor counts it
  struct rusage_info_v4 ri;
  return proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ri) == 0 ? ri.ri_phys_footprint : 0;
}

static NSArray<NSValue *> *Processes(void) {   // this user's
  int n = proc_listpids(PROC_UID_ONLY, getuid(), NULL, 0);
  NSMutableData *pids = [NSMutableData dataWithLength:(NSUInteger)n + 64 * sizeof(pid_t)];
  n = proc_listpids(PROC_UID_ONLY, getuid(), pids.mutableBytes, (int)pids.length) / (int)sizeof(pid_t);
  NSMutableArray *all = [NSMutableArray array];
  for (int i = 0; i < n; i++) {
    struct proc_bsdinfo bi;
    pid_t pid = ((pid_t *)pids.mutableBytes)[i];
    if (pid > 0 && proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sizeof bi) == sizeof bi) {
      Process p = { pid, (pid_t)bi.pbi_ppid, (time_t)bi.pbi_start_tvsec, Memory(pid) };
      [all addObject:[NSValue valueWithBytes:&p objCType:@encode(Process)]];
    }
  }
  return all;
}

// `pid` and everything it started, but for the processes in `without`.
static NSIndexSet *Tree(pid_t pid, NSArray<NSValue *> *processes, NSIndexSet *without) {
  NSMutableIndexSet *tree = [NSMutableIndexSet indexSetWithIndex:(NSUInteger)pid];
  for (NSUInteger before = 0; before != tree.count;) {
    before = tree.count;
    for (NSValue *v in processes) {
      Process p;
      [v getValue:&p size:sizeof p];
      if ([tree containsIndex:(NSUInteger)p.ppid] && ![without containsIndex:(NSUInteger)p.pid]) {
        [tree addIndex:(NSUInteger)p.pid];
      }
    }
  }
  return tree;
}
static uint64_t MemoryOf(NSIndexSet *tree, NSArray<NSValue *> *processes) {
  uint64_t sum = 0;
  for (NSValue *v in processes) {
    Process p;
    [v getValue:&p size:sizeof p];
    sum += [tree containsIndex:(NSUInteger)p.pid] ? p.memory : 0;
  }
  return sum;
}

static NSString *PathOf(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  return proc_pidpath(pid, path, sizeof path) > 0 ? @(path) : nil;
}

static NSArray<NSString *> *ArgumentsOf(pid_t pid) {
  int mib[] = { CTL_KERN, KERN_PROCARGS2, pid };
  size_t size = 0;
  if (sysctl(mib, 3, NULL, &size, NULL, 0)) {
    return nil;
  }
  NSMutableData *d = [NSMutableData dataWithLength:size + 1];
  if (sysctl(mib, 3, d.mutableBytes, &size, NULL, 0) || size < sizeof(int)) {
    return nil;
  }
  // argc, the executable's path, padding, then the arguments
  const char *p = d.bytes, *end = p + size;
  int argc = *(const int *)p;
  p += sizeof argc;
  p += strlen(p);
  while (p < end && !*p) {
    p++;
  }
  NSMutableArray *args = [NSMutableArray array];
  for (int i = 0; i < argc && p < end; i++) {
    [args addObject:@(p) ?: @""];
    p += strlen(p) + 1;
  }
  return args;
}

NSString *SROwnerOf(pid_t pid) {
  static NSSet *passed;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    passed = [NSSet setWithObjects:@"sh", @"bash", @"zsh", @"fish", @"dash", @"login", @"env", @"make", @"gmake", @"xargs", @"timeout", @"perl",
                                   @"python3", @"Python", @"ruby", @"node", @"simrun", @"simctl", @"xcrun", @"xcodebuild", nil];
  });
  while (pid > 1) {
    char name[2 * MAXCOMLEN + 1] = {0};
    struct proc_bsdinfo bi;
    if (proc_name(pid, name, sizeof name) <= 0 || proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sizeof bi) != sizeof bi) {
      return nil;
    }
    if (![passed containsObject:@(name)]) {
      return @(name);
    }
    pid = (pid_t)bi.pbi_ppid;
  }
  return nil;
}

// ---------------------------------------------------------------- SimRuns
NSDictionary *SRAskServer(NSString *path, NSDictionary *request) {
  struct sockaddr_un a;
  int s = simrund_socket_addr(path.fileSystemRepresentation, &a) ? -1 : socket(AF_UNIX, SOCK_STREAM, 0);
  struct timeval patience = { .tv_sec = 3 };
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
  setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &patience, sizeof patience);
  int on = 1;
  setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
  NSDictionary *reply = nil;
  if (s >= 0 && connect(s, (struct sockaddr *)&a, sizeof a) == 0 && simrund_send(s, (__bridge CFDictionaryRef)request, NULL, 0) == 0) {
    reply = CFBridgingRelease(simrund_recv(s, NULL, NULL));
  }
  if (s >= 0) {
    close(s);
  }
  return reply ?: @{ @"error": @"This SimRun doesn't answer", @"code": @"failed" };
}

// The Unix socket process `pid` listens on.
static NSString *ListeningSocketOf(pid_t pid) {
  int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
  NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)MAX(size, 0)];
  size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, d.mutableBytes, (int)d.length);
  const struct proc_fdinfo *fds = d.bytes;
  for (int i = 0; i < size / (int)sizeof *fds; i++) {
    struct socket_fdinfo s;
    if (fds[i].proc_fdtype == PROX_FDTYPE_SOCKET && proc_pidfdinfo(pid, fds[i].proc_fd, PROC_PIDFDSOCKETINFO, &s, sizeof s) == sizeof s &&
        s.psi.soi_family == AF_UNIX && (s.psi.soi_options & SO_ACCEPTCONN) && s.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path[0]) {
      return @(s.psi.soi_proto.pri_un.unsi_addr.ua_sun.sun_path);
    }
  }
  return nil;
}

NSArray<NSDictionary *> *SRRunningServers(void) {
  NSArray *processes = Processes();
  NSMutableArray *servers = [NSMutableArray array];
  for (NSValue *v in processes) {
    Process p;
    [v getValue:&p size:sizeof p];
    NSString *path = PathOf(p.pid), *name = path.lastPathComponent;
    NSString *socket = [name isEqual:@"SimRun"] || [name isEqual:@"simrund"] ? ListeningSocketOf(p.pid) : nil;
    if (!socket) {
      continue;
    }
    NSRange build = [path rangeOfString:@"/build/"], bundle = [path rangeOfString:@"/Contents/MacOS/"];
    NSString *place = build.length ? [path substringToIndex:build.location] : bundle.length ? [path substringToIndex:bundle.location] : path;
    NSDictionary *reply = SRAskServer(socket, @{ @"action": @"list" });
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableIndexSet *pids = [NSMutableIndexSet indexSet];
    for (NSDictionary *i in reply[@"instances"]) {
      NSMutableDictionary *app = [i mutableCopy];
      app[@"memory"] = @(Memory([i[@"pid"] intValue]));
      [apps addObject:app];
      [pids addIndex:[i[@"pid"] unsignedIntegerValue]];
    }
    NSMutableDictionary *server = [@{ @"pid": @(p.pid), @"socket": socket, @"place": place, @"apps": apps,
                                      @"memory": @(MemoryOf(Tree(p.pid, processes, pids), processes)) } mutableCopy];
    server[@"error"] = reply[@"error"];
    [servers addObject:server];
  }
  return servers;
}

// ---------------------------------------------------------------- simulators
// A simulator is what its launchd_sim runs, whose argument is a file in <device set>/<UDID>/data.
NSArray<NSDictionary *> *SRBootedSimulators(void) {
  NSArray *processes = Processes();
  NSMutableArray *simulators = [NSMutableArray array];
  NSMutableDictionary<NSNumber *, NSArray *> *clients = [NSMutableDictionary dictionary];   // what may be using one
  NSMutableDictionary<NSNumber *, NSNumber *> *started = [NSMutableDictionary dictionary];
  for (NSValue *v in processes) {
    Process p;
    [v getValue:&p size:sizeof p];
    char name[2 * MAXCOMLEN + 1] = {0};
    proc_name(p.pid, name, sizeof name);
    if (!strcmp(name, "simctl") || !strcmp(name, "xcodebuild")) {
      clients[@(p.pid)] = ArgumentsOf(p.pid) ?: @[];
    }
    if (!strcmp(name, "launchd_sim")) {
      started[@(p.pid)] = @(p.started);
    }
  }
  for (NSNumber *pid in started) {
    NSString *file = nil;
    for (NSString *arg in ArgumentsOf(pid.intValue)) {
      file = [arg containsString:@"/data/"] ? arg : file;
    }
    NSString *home = [file substringToIndex:[file rangeOfString:@"/data/" options:NSBackwardsSearch].location];
    NSDictionary *device = home ? [NSDictionary dictionaryWithContentsOfFile:[home stringByAppendingPathComponent:@"device.plist"]] : nil;
    if (!device) {
      continue;
    }
    NSString *udid = home.lastPathComponent;
    NSIndexSet *tree = Tree(pid.intValue, processes, nil);
    NSMutableOrderedSet *apps = [NSMutableOrderedSet orderedSet];
    [tree enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
      NSString *path = PathOf((pid_t)i);
      if ([path containsString:@"/Bundle/Application/"] && ![path containsString:@"/PlugIns/"]) {
        [apps addObject:path.stringByDeletingLastPathComponent.lastPathComponent.stringByDeletingPathExtension];
      }
    }];
    // "com.apple.CoreSimulator.SimRuntime.iOS-27-2" -> "iOS 27.2"
    NSMutableArray *version = [[[device[@"runtime"] componentsSeparatedByString:@"."].lastObject componentsSeparatedByString:@"-"] mutableCopy];
    NSString *platform = version.firstObject ?: @"";
    [version removeObjectAtIndex:0];
    NSMutableDictionary *s = [@{ @"udid": udid, @"set": home.stringByDeletingLastPathComponent, @"name": device[@"name"] ?: udid,
                                 @"runtime": [NSString stringWithFormat:@"%@ %@", platform, [version componentsJoinedByString:@"."]],
                                 @"started": [NSDate dateWithTimeIntervalSince1970:started[pid].doubleValue], @"apps": apps.array,
                                 @"memory": @(MemoryOf(tree, processes)) } mutableCopy];
    for (NSNumber *client in clients) {
      if ([[clients[client] componentsJoinedByString:@" "] containsString:udid]) {
        struct proc_vnodepathinfo vi;
        s[@"owner"] = SROwnerOf(client.intValue);
        if (proc_pidinfo(client.intValue, PROC_PIDVNODEPATHINFO, 0, &vi, sizeof vi) == sizeof vi) {
          s[@"cwd"] = @(vi.pvi_cdir.vip_path);
        }
      }
    }
    [simulators addObject:s];
  }
  return simulators;
}

// What simctl prints, a few lines at most; nil if it fails.
static NSString *RunSimctl(NSArray<NSString *> *args, NSError **error) {
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcrun"];
  t.arguments = [@[ @"simctl" ] arrayByAddingObjectsFromArray:args];
  NSPipe *output = [NSPipe pipe], *errors = [NSPipe pipe];
  t.standardOutput = output;
  t.standardError = errors;
  if (![t launchAndReturnError:error]) {
    return nil;
  }
  NSString *problem = [[NSString alloc] initWithData:[errors.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
  NSString *text = [[NSString alloc] initWithData:[output.fileHandleForReading readDataToEndOfFile] encoding:NSUTF8StringEncoding];
  [t waitUntilExit];
  if (!t.terminationStatus) {
    return text ?: @"";
  }
  if (error) {
    *error = [NSError errorWithDomain:@"simctl" code:t.terminationStatus userInfo:@{ NSLocalizedDescriptionKey: problem ?: @"" }];
  }
  return nil;
}
static NSError *Simctl(NSDictionary *simulator, NSArray<NSString *> *args) {
  NSError *e = nil;
  RunSimctl([@[ @"--set", simulator[@"set"] ] arrayByAddingObjectsFromArray:args], &e);
  return e;
}
NSString *SRSimulatorContainer(NSString *simulator, NSString *ident, NSDictionary<NSString *, NSString *> **groups, NSError **error) {
  NSString *data = RunSimctl(@[ @"get_app_container", simulator, ident, @"data" ], error);
  NSString *lines = data ? RunSimctl(@[ @"get_app_container", simulator, ident, @"groups" ], error) : nil;
  if (!lines) {
    return nil;
  }
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *line in [lines componentsSeparatedByString:@"\n"]) {
    NSArray *parts = [line componentsSeparatedByString:@"\t"];
    if (parts.count == 2) {
      found[parts[0]] = parts[1];
    }
  }
  *groups = found;
  return [data stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
}
NSError *SRShutDownSimulator(NSDictionary *simulator) {
  return Simctl(simulator, @[ @"shutdown", simulator[@"udid"] ]);
}
NSData *SRSimulatorScreenshot(NSDictionary *simulator) {
  NSString *file = [NSTemporaryDirectory() stringByAppendingFormat:@"simrun-%@-%d.jpg", simulator[@"udid"], getpid()];
  Simctl(simulator, @[ @"io", simulator[@"udid"], @"screenshot", @"--type=jpeg", file ]);
  NSData *jpeg = [NSData dataWithContentsOfFile:file];
  unlink(file.fileSystemRepresentation);
  return jpeg;
}

// ---------------------------------------------------------------- words
// The branch checked out in the work tree `path` is in.
static NSString *BranchOf(NSString *path) {
  for (; path.length > 1; path = path.stringByDeletingLastPathComponent) {
    NSString *git = [path stringByAppendingPathComponent:@".git"];
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:git isDirectory:&dir]) {
      continue;
    }
    if (!dir) {   // a linked work tree: "gitdir: <path>"
      NSString *link = [NSString stringWithContentsOfFile:git encoding:NSUTF8StringEncoding error:nil];
      git = [[link stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] stringByReplacingOccurrencesOfString:@"gitdir: " withString:@""];
    }
    NSString *head = [NSString stringWithContentsOfFile:[git stringByAppendingPathComponent:@"HEAD"] encoding:NSUTF8StringEncoding error:nil];
    head = [head stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    return [head hasPrefix:@"ref: refs/heads/"] ? [head substringFromIndex:16] : nil;
  }
  return nil;
}
NSString *SRDescribeFolder(NSString *path) {
  NSString *branch = BranchOf(path), *home = @(simrund_home());
  NSString *shown = [path isEqualToString:home] || [path hasPrefix:[home stringByAppendingString:@"/"]] ? [@"~" stringByAppendingString:[path substringFromIndex:home.length]] : path;
  return branch ? [NSString stringWithFormat:@"%@ (%@)", shown, branch] : shown;
}
NSString *SRDescribeMemory(uint64_t bytes) {
  double mb = bytes / 1048576.0;
  return mb < 1000 ? [NSString stringWithFormat:@"%.0f MB", mb] : [NSString stringWithFormat:@"%.1f GB", mb / 1024];
}
NSString *SRDescribeDuration(NSTimeInterval s) {
  long m = (long)MAX(s, 0) / 60;
  return m < 1 ? [NSString stringWithFormat:@"%ld s", (long)MAX(s, 0)] : m < 60 ? [NSString stringWithFormat:@"%ld min", m]
      : m < 48 * 60 ? [NSString stringWithFormat:@"%ld h %ld min", m / 60, m % 60] : [NSString stringWithFormat:@"%ld days", m / 1440];
}
