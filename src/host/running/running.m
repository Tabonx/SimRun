// running.m — see running.h.
#import "running.h"
#import "../closed/closed.h"
#include <libgen.h>
#include <libproc.h>
#include <mach-o/dyld.h>
#include <sys/proc_info.h>
#include <sys/sysctl.h>
#include "skyroomd_proto.h"

// ---------------------------------------------------------------- processes
static uint64_t Memory(pid_t pid) {
  struct rusage_info_v4 ri;
  return proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ri) == 0 ? ri.ri_phys_footprint : 0;
}

// The arguments of a process as the kernel keeps them, each with its terminating zero.
static NSData *ArgumentsOf(pid_t pid) {
  int mib[] = { CTL_KERN, KERN_PROCARGS2, pid };
  size_t size = 0;
  if (sysctl(mib, 3, NULL, &size, NULL, 0)) {
    return nil;
  }
  NSMutableData *d = [NSMutableData dataWithLength:size + 1];
  if (sysctl(mib, 3, d.mutableBytes, &size, NULL, 0) || size < sizeof(int)) {
    return nil;
  }
  // argc, the executable's path, padding, the arguments, the environment
  const char *p = d.bytes, *end = p + size;
  int argc = *(const int *)p;
  p += sizeof argc;
  p += strlen(p);
  while (p < end && !*p) {
    p++;
  }
  const char *first = p;
  for (int i = 0; i < argc && p < end; i++) {
    p += strlen(p) + 1;
  }
  return [d subdataWithRange:NSMakeRange((NSUInteger)(first - (const char *)d.bytes), (NSUInteger)(p - first))];
}

static NSString *PathOf(pid_t pid) {
  char path[PROC_PIDPATHINFO_MAXSIZE];
  if (proc_pidpath(pid, path, sizeof path) > 0) {
    return @(path);
  }
  const char *started = ArgumentsOf(pid).bytes;   // there is no path any more once a new build has replaced the file
  return started && *started == '/' ? @(started) : nil;
}

// The agent whose script a node or Python process runs, or nil: `node /opt/homebrew/bin/gemini`, `python3 -m aider`,
// `node …/node_modules/@openai/codex/bin/start.js`, or what the script calls itself (process.title).
static NSString *AgentRunBy(pid_t pid) {
  static NSSet *agents;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    agents = [NSSet setWithObjects:@"aider", @"amp", @"claude", @"claude-code", @"claude-agent-sdk", @"cline", @"codex", @"copilot", @"cursor-agent", @"gemini", @"gemini-cli",
                                   @"kimi", @"openhands", @"opencode", @"qwen", @"qwen-code", nil];
  });
  NSData *arguments = ArgumentsOf(pid);
  NSString *text = [[NSString alloc] initWithData:arguments ?: [NSData data] encoding:NSUTF8StringEncoding];
  NSUInteger n = 0;
  for (NSString *arg in [text componentsSeparatedByString:@"\0"]) {
    BOOL script = n++ && ![arg hasPrefix:@"-"];
    NSArray<NSString *> *path = arg.pathComponents;
    NSUInteger package = [path indexOfObject:@"node_modules"];
    package = package == NSNotFound ? 0 : package + 1;
    package += package && package < path.count && [path[package] hasPrefix:@"@"];
    for (NSString *name in @[ arg.lastPathComponent.stringByDeletingPathExtension, package && package < path.count ? path[package] : @"" ]) {
      if ([agents containsObject:name]) {
        return name;
      }
    }
    if (script) {   // the rest are its arguments
      break;
    }
  }
  return nil;
}

BOOL SRIsPerson(NSString *owner) {
  static NSSet *terminals;
  static dispatch_once_t once;
  dispatch_once(&once, ^{   // as proc_name() has them; "Code Helper" runs the terminals of Visual Studio Code, "stable" is Warp
    terminals = [NSSet setWithObjects:SR_OWN, @"Terminal", @"iTerm2", @"ghostty", @"kitty", @"alacritty", @"wezterm-gui", @"stable", @"Hyper", @"rio", @"tmux",
                                      @"screen", @"zellij", @"Code Helper", @"Code - Insiders Helper", @"Cursor Helper", @"zed", @"T3 Code", @"T3 Code (Beta)", nil];
  });
  return owner && ([terminals containsObject:owner] || [owner hasPrefix:@"iTermServer"]);
}

NSString *SROwnerOf(pid_t pid) {
  static NSSet *passed, *interpreters;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    interpreters = [NSSet setWithObjects:@"node", @"python3", @"Python", nil];
    passed = [NSSet setWithObjects:@"sh", @"bash", @"zsh", @"fish", @"dash", @"login", @"env", @"make", @"gmake", @"gnumake", @"xargs", @"timeout", @"lockf", @"nice", @"perl",
                                   @"python3", @"Python", @"ruby", @"node", @"skyroom", @"simctl", @"xcrun", @"xcodebuild", nil];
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
    NSString *agent = [interpreters containsObject:@(name)] ? AgentRunBy(pid) : nil;
    if (agent) {
      return agent;
    }
    pid = (pid_t)bi.pbi_ppid;
  }
  return nil;
}

// ---------------------------------------------------------------- SkyRooms
NSString *SROwnApp(void) {
  char exe[PATH_MAX], real[PATH_MAX];
  uint32_t len = sizeof exe;
  _NSGetExecutablePath(exe, &len);
  if (!realpath(exe, real)) {
    strlcpy(real, exe, sizeof real);
  }
  NSString *dir = @(dirname(real));
  for (NSString *rel in @[ @"../..", @"../SkyRoom.app" ]) {
    NSString *app = [dir stringByAppendingPathComponent:rel].stringByStandardizingPath;
    if (access([app stringByAppendingPathComponent:@"Contents/MacOS/SkyRoom"].fileSystemRepresentation, X_OK) == 0) {
      return app;
    }
  }
  return nil;
}
NSString *SRAppOf(const char *executable) {
  NSString *path = @(executable);
  NSUInteger end = [path rangeOfString:@"/Contents/"].location;
  return end == NSNotFound ? path : [path substringToIndex:end];
}
static id InfoOf(NSString *app, NSString *key) {
  return [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]][key];
}
static NSString *ServersApp(void) {
  return SRAppOf(getenv("SKYROOM_SERVER") ?: SROwnApp().fileSystemRepresentation ?: "");
}
NSString *SRNameOf(NSString *app) {
  return InfoOf(app, @"CFBundleName");
}
NSString *SRAppName(void) {
  static NSString *name;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    name = SRNameOf(ServersApp()) ?: @"skyroomd";
  });
  return name;
}
NSString *SRAppKind(void) {
  static NSString *kind;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    kind = InfoOf(ServersApp(), @"SRKind");
  });
  return kind;
}
NSString *SRSkyroomCommand(void) {
  if (!getenv("SKYROOMD_SOCKET") && !SRAppKind()) {
    return @"skyroom";
  }
  char socket[1024];
  skyroomd_socket_path(socket, sizeof socket);
  return [NSString stringWithFormat:@"SKYROOMD_SOCKET='%s' skyroom", socket];
}
const char *skyroomd_folder(void) {
  return [SRAppName() stringByReplacingOccurrencesOfString:@" " withString:@""].UTF8String;
}

NSDictionary *SRAskServer(NSString *path, NSDictionary *request, NSTimeInterval timeout) {
  struct sockaddr_un a;
  int s = skyroomd_socket_addr(path.fileSystemRepresentation, &a) ? -1 : socket(AF_UNIX, SOCK_STREAM, 0);
  struct timeval patience = { .tv_sec = (time_t)timeout };
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &patience, sizeof patience);
  setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &patience, sizeof patience);
  int on = 1;
  setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
  NSDictionary *reply = nil;
  if (s >= 0 && connect(s, (struct sockaddr *)&a, sizeof a) == 0 && skyroomd_send(s, (__bridge CFDictionaryRef)request, NULL, 0) == 0) {
    reply = CFBridgingRelease(skyroomd_recv(s, NULL, NULL));
  }
  if (s >= 0) {
    close(s);
  }
  return reply ?: @{ @"error": @"This SkyRoom doesn't answer", @"code": @"no_answer" };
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
  SRLook *look = [SRLook now];
  NSArray<NSDictionary *> *found = look.servers;
  NSMutableArray<NSMutableDictionary *> *servers = [NSMutableArray array];
  for (NSDictionary *s in found) {
    [servers addObject:[s mutableCopy]];
  }
  dispatch_apply(servers.count, DISPATCH_APPLY_AUTO, ^(size_t n) {   // one that hangs holds up no other
    NSMutableDictionary *server = servers[n];
    NSDictionary *reply = SRAskServer(server[@"socket"], @{ @"action": @"list" }, 3);
    NSMutableArray *apps = [NSMutableArray array];
    NSMutableIndexSet *pids = [NSMutableIndexSet indexSet];
    for (NSDictionary *i in reply[@"instances"]) {
      NSMutableDictionary *app = [i mutableCopy];
      app[@"memory"] = @([look memoryOf:[i[@"pid"] intValue]]);
      [apps addObject:app];
      [pids addIndex:[i[@"pid"] unsignedIntegerValue]];
    }
    server[@"apps"] = apps;
    server[@"memory"] = @([look memoryOfTree:[server[@"pid"] intValue] without:pids]);
    server[@"error"] = reply[@"error"];
  });
  return servers;
}

// ---------------------------------------------------------------- one look
@implementation SRLook {
  NSData *_table;   // struct kinfo_proc
  NSArray *_simulators;
  NSMutableDictionary<NSNumber *, NSData *> *_arguments;   // of what may be using a simulator
}
+ (instancetype)now {
  int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_UID, (int)getuid() };
  size_t size = 0;
  sysctl(mib, 4, NULL, &size, NULL, 0);   // with room for a few more
  NSMutableData *table = [NSMutableData dataWithLength:size + 64 * sizeof(struct kinfo_proc)];
  size = table.length;
  SRLook *look = [self new];
  if (sysctl(mib, 4, table.mutableBytes, &size, NULL, 0) == 0) {
    table.length = size;
    look->_table = table;
  }
  return look;
}

- (void)each:(void (^)(pid_t pid, pid_t parent, const char *name, time_t started))block {
  const struct kinfo_proc *p = _table.bytes;
  for (NSUInteger i = 0; i < _table.length / sizeof *p; i++) {
    if (p[i].kp_proc.p_stat != SZOMB) {
      block(p[i].kp_proc.p_pid, p[i].kp_eproc.e_ppid, p[i].kp_proc.p_comm, p[i].kp_proc.p_starttime.tv_sec);
    }
  }
}

- (NSDate *)startOf:(pid_t)pid {
  __block NSDate *found = nil;
  [self each:^(pid_t p, pid_t parent, const char *name, time_t started) {
    if (p == pid) {
      found = [NSDate dateWithTimeIntervalSince1970:started];
    }
  }];
  return found;
}

- (uint64_t)memoryOf:(pid_t)pid {
  return Memory(pid);
}

- (NSIndexSet *)treeOf:(pid_t)pid without:(NSIndexSet *)without {
  NSMutableIndexSet *tree = [NSMutableIndexSet indexSetWithIndex:(NSUInteger)pid];
  for (NSUInteger before = 0; before != tree.count;) {
    before = tree.count;
    [self each:^(pid_t p, pid_t parent, const char *name, time_t started) {
      if ([tree containsIndex:(NSUInteger)parent] && ![without containsIndex:(NSUInteger)p]) {
        [tree addIndex:(NSUInteger)p];
      }
    }];
  }
  return tree;
}

- (uint64_t)memoryOfTree:(pid_t)pid without:(NSIndexSet *)without {
  __block uint64_t sum = 0;
  [[self treeOf:pid without:without] enumerateIndexesUsingBlock:^(NSUInteger p, BOOL *stop) {
    sum += Memory((pid_t)p);
  }];
  return sum;
}

- (NSArray<NSDictionary *> *)servers {
  NSMutableArray *servers = [NSMutableArray array];
  [self each:^(pid_t pid, pid_t parent, const char *name, time_t started) {
    NSString *socket = !strcmp(name, "SkyRoom") || !strcmp(name, "skyroomd") ? ListeningSocketOf(pid) : nil, *path = socket ? PathOf(pid) : nil;
    if (path) {
      NSRange build = [path rangeOfString:@"/build/"], bundle = [path rangeOfString:@"/Contents/"];
      NSString *place = build.length ? [path substringToIndex:build.location] : bundle.length ? [path substringToIndex:bundle.location] : path;
      [servers addObject:@{ @"pid": @(pid), @"socket": socket, @"place": place }];
    }
  }];
  return servers;
}

- (BOOL)showsSimulators {
  __block BOOL shows = NO;
  [self each:^(pid_t pid, pid_t parent, const char *name, time_t started) {
    shows |= !strcmp(name, "Simulator") || !strcmp(name, "DeviceHub");
  }];
  return shows;
}

// A simulator is what its launchd_sim runs, whose argument is a file in <device set>/<UDID>/data.
- (NSArray<NSDictionary *> *)simulators {
  if (_simulators) {
    return _simulators;
  }
  NSMutableArray *simulators = [NSMutableArray array];
  [self each:^(pid_t pid, pid_t parent, const char *name, time_t started) {
    if (strcmp(name, "launchd_sim")) {
      return;
    }
    NSData *arguments = ArgumentsOf(pid);
    NSString *text = [[NSString alloc] initWithBytes:arguments.bytes length:arguments.length encoding:NSUTF8StringEncoding], *home = nil;
    for (NSString *arg in [text componentsSeparatedByString:@"\0"]) {
      NSRange data = [arg rangeOfString:@"/data/" options:NSBackwardsSearch];
      home = data.length ? [arg substringToIndex:data.location] : home;
    }
    NSDictionary *device = home ? [NSDictionary dictionaryWithContentsOfFile:[home stringByAppendingPathComponent:@"device.plist"]] : nil;
    if (!device) {
      return;
    }
    // "com.apple.CoreSimulator.SimRuntime.iOS-27-2" -> "iOS 27.2"
    NSMutableArray *version = [[[device[@"runtime"] componentsSeparatedByString:@"."].lastObject componentsSeparatedByString:@"-"] mutableCopy];
    NSString *platform = version.firstObject ?: @"";
    [version removeObjectAtIndex:0];
    [simulators addObject:@{ @"pid": @(pid), @"udid": home.lastPathComponent, @"set": home.stringByDeletingLastPathComponent,
                             @"name": device[@"name"] ?: home.lastPathComponent,
                             @"runtime": [NSString stringWithFormat:@"%@ %@", platform, [version componentsJoinedByString:@"."]],
                             @"started": [NSDate dateWithTimeIntervalSince1970:started] }];
  }];
  return _simulators = simulators;
}

// The arguments of all processes but those in simulators, whose own daemons are given their paths.
- (NSDictionary<NSNumber *, NSData *> *)arguments {
  if (!_arguments) {
    NSMutableIndexSet *inside = [NSMutableIndexSet indexSet];
    for (NSDictionary *s in self.simulators) {
      [inside addIndexes:[self treeOf:[s[@"pid"] intValue] without:nil]];
    }
    _arguments = [NSMutableDictionary dictionary];
    [self each:^(pid_t pid, pid_t parent, const char *name, time_t started) {
      if (![inside containsIndex:(NSUInteger)pid]) {
        self->_arguments[@(pid)] = ArgumentsOf(pid);
      }
    }];
  }
  return _arguments;
}

- (NSDictionary *)detailsOfSimulator:(NSDictionary *)s {
  pid_t launchd = [s[@"pid"] intValue];
  NSIndexSet *tree = [self treeOf:launchd without:nil];
  NSMutableOrderedSet *apps = [NSMutableOrderedSet orderedSet];
  __block time_t appStarted = 0;
  __block uint64_t memory = 0;
  [self each:^(pid_t pid, pid_t parent, const char *name, time_t started) {
    if (![tree containsIndex:(NSUInteger)pid]) {
      return;
    }
    memory += Memory(pid);
    NSString *path = PathOf(pid);
    if ([path containsString:@"/Bundle/Application/"] && ![path containsString:@"/PlugIns/"]) {
      [apps addObject:path.stringByDeletingLastPathComponent.lastPathComponent.stringByDeletingPathExtension];
      appStarted = MAX(appStarted, started);
    }
  }];
  NSMutableDictionary *details = [@{ @"memory": @(memory), @"apps": apps.array } mutableCopy];
  details[@"appStarted"] = appStarted ? [NSDate dateWithTimeIntervalSince1970:appStarted] : nil;
  const char *udid = [s[@"udid"] UTF8String], *byName = [@"name=" stringByAppendingString:s[@"name"]].UTF8String;   // xcodebuild -destination 'platform=…,name=…'
  [self.arguments enumerateKeysAndObjectsUsingBlock:^(NSNumber *pid, NSData *arguments, BOOL *stop) {
    const char *all = arguments.bytes, *named = memmem(all, arguments.length, byName, strlen(byName)), *after = named ? named + strlen(byName) : NULL;
    if (memmem(all, arguments.length, udid, strlen(udid)) || (after && (!*after || *after == ','))) {
      struct proc_vnodepathinfo vi;
      details[@"owner"] = SROwnerOf(pid.intValue);
      if (proc_pidinfo(pid.intValue, PROC_PIDVNODEPATHINFO, 0, &vi, sizeof vi) == sizeof vi) {
        details[@"cwd"] = @(vi.pvi_cdir.vip_path);
      }
      *stop = YES;
    }
  }];
  return details;
}
@end

// ---------------------------------------------------------------- simctl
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
// ---------------------------------------------------------------- words
static NSDictionary *WorkTree(NSString *path, BOOL closedToo) {
  if (!closedToo && SRIsClosed(path)) {
    return nil;
  }
  for (; path.length > 1; path = path.stringByDeletingLastPathComponent) {
    NSString *git = [path stringByAppendingPathComponent:@".git"], *repository = path;
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:git isDirectory:&dir]) {
      NSString *project = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"info.plist"]][@"WorkspacePath"];   // in DerivedData
      if ([project isKindOfClass:NSString.class] && ![project hasPrefix:path]) {
        NSString *folder = project.stringByDeletingLastPathComponent.lastPathComponent;
        return WorkTree(project, closedToo) ?: @{ @"repository": folder, @"folder": folder, @"root": project.stringByDeletingLastPathComponent };
      }
      continue;
    }
    if (!dir) {   // a linked work tree: "gitdir: <repository>/.git/worktrees/<name>"
      NSString *link = [NSString stringWithContentsOfFile:git encoding:NSUTF8StringEncoding error:nil];
      git = [[link stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] stringByReplacingOccurrencesOfString:@"gitdir: " withString:@""];
      NSRange main = [git rangeOfString:@"/.git/worktrees/"];
      repository = main.length ? [git substringToIndex:main.location] : path;
    }
    NSString *head = nil;
    if (closedToo || !SRIsClosed(git)) {
      head = [NSString stringWithContentsOfFile:[git stringByAppendingPathComponent:@"HEAD"] encoding:NSUTF8StringEncoding error:nil];
    }
    head = [head stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    NSMutableDictionary *d = [@{ @"repository": repository.lastPathComponent, @"folder": path.lastPathComponent, @"root": path } mutableCopy];
    d[@"branch"] = [head hasPrefix:@"ref: refs/heads/"] ? [head substringFromIndex:16] : nil;
    return d;
  }
  return nil;
}
NSDictionary *SRWorkTreeOf(NSString *path) {
  return WorkTree(path, YES);
}
NSDictionary *SRWorkTreeOfRun(NSDictionary *run) {
  BOOL closedToo = ![run[@"platform"] isEqual:@"macOS"];
  return WorkTree(run[@"cwd"], closedToo) ?: WorkTree(run[@"app"] ?: run[@"executable"], closedToo);
}
static NSString *CheckoutOf(NSDictionary *run) {
  NSString *cwd = run[@"cwd"], *app = run[@"app"] ?: run[@"executable"];
  NSDictionary *tree = run[@"repository"] ? run : SRWorkTreeOfRun(run);
  if (!tree) {
    return cwd.length > 1 ? cwd.lastPathComponent : app.stringByDeletingLastPathComponent.lastPathComponent;
  }
  NSString *what = tree[@"branch"] ?: tree[@"folder"];
  return [what isEqual:tree[@"repository"]] || !what ? tree[@"repository"] : [NSString stringWithFormat:@"%@, %@", tree[@"repository"], what];
}
NSString *SRRunPlace(NSDictionary *run, NSArray<NSDictionary *> *others) {
  NSString *checkout = CheckoutOf(run), *app = run[@"bundleID"] ? @"bundleID" : @"title";
  NSString *identity = run[@"launchID"] ? @"launchID" : @"pid";
  NSMutableString *place = [checkout mutableCopy];
  others = [others filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *other, NSDictionary *b) {
    return ![other[identity] isEqual:run[identity]] && [other[app] isEqual:run[app]] && [CheckoutOf(other) isEqual:checkout];
  }]];
  for (NSString *key in @[ @"profile", @"device", @"pid" ]) {
    NSArray *same = [others filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *other, NSDictionary *b) {
      return other[key] == run[key] || [other[key] isEqual:run[key]];
    }]];
    if (others.count && ([key isEqual:@"profile"] || same.count < others.count)) {
      [place appendFormat:[key isEqual:@"pid"] ? @" · pid %@" : @" · %@", run[key] ?: @"Default"];
    }
    others = same;
  }
  return place;
}
static NSString *WithTilde(NSString *path) {
  NSString *home = @(skyroomd_home());
  return [path isEqualToString:home] || [path hasPrefix:[home stringByAppendingString:@"/"]] ? [@"~" stringByAppendingString:[path substringFromIndex:home.length]] : path;
}
NSString *SRDescribeFolder(NSString *path) {
  NSString *branch = SRWorkTreeOf(path)[@"branch"], *shown = WithTilde(path);
  return branch ? [NSString stringWithFormat:@"%@ (%@)", shown, branch] : shown;
}
NSString *SRShortFolder(NSString *path) {
  NSDictionary *tree = SRWorkTreeOf(path);
  if (tree) {   // no branch: a detached HEAD
    return [NSString stringWithFormat:@"%@, %@", tree[@"repository"], tree[@"branch"] ?: path.lastPathComponent];
  }
  NSString *shown = WithTilde(path);
  NSArray<NSString *> *parts = shown.pathComponents;
  return parts.count <= 3 ? shown : [@"…/" stringByAppendingString:[[parts subarrayWithRange:NSMakeRange(parts.count - 2, 2)] componentsJoinedByString:@"/"]];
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
