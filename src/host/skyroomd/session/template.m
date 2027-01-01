// template.m: see template.h; src/sim/shims/template is the other side.
#import "template.h"
#import "spawn.h"
#include "template_proto.h"
#include <fcntl.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern int fileport_makeport(int fd, mach_port_t *port);

static const NSTimeInterval kIdle = 3600;    // how long one is kept after its last launch
static const NSUInteger kSpareVariables = 64;   // more environment variables than the first launch had

// Everything that is read before a template stops: by dyld, libobjc and libSystem's parts (malloc, dispatch, pthread, xpc,
// asl, trace). A launch with other values needs another template; the rest is replaced in the fork.
static BOOL ReadBeforeFork(NSString *variable) {
  static NSArray *prefixes;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    prefixes = @[ @"DYLD_", @"Malloc", @"_Malloc", @"OBJC_", @"NSZombie", @"LIBDISPATCH_", @"DISPATCH_", @"PTHREAD_", @"XPC_", @"OS", @"ASL_",
                  @"RES_", @"SYSINFO_", @"Sanitizers", @"BoundsSafety", @"SIMULATOR_ROOT=", @"SIMULATOR_VERSION_INFO=", @"IPHONE_SIMULATOR_ROOT=",
                  @"__TRIFactors", @"XBS_" ];
  });
  for (NSString *p in prefixes) {
    if ([variable hasPrefix:p]) {
      return YES;
    }
  }
  return NO;
}

static NSString *Stamp(NSString *path) {
  struct stat s;
  if (stat(path.fileSystemRepresentation, &s)) {
    return @"";
  }
  return [NSString stringWithFormat:@"%d/%llu %lld %ld.%09ld %ld.%09ld", s.st_dev, s.st_ino, s.st_size, s.st_mtimespec.tv_sec, s.st_mtimespec.tv_nsec,
                                    s.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec];
}

static BOOL ChangedSince(NSDate *when, NSString *path) {
  struct stat s;
  return stat(path.fileSystemRepresentation, &s) || s.st_ctimespec.tv_sec + s.st_ctimespec.tv_nsec / 1e9 > when.timeIntervalSince1970;
}

@interface SRTemplate ()
@property (copy) NSString *key;
@property (copy) mach_port_t (^bootstrap)(void);
@property (readonly) NSArray<NSString *> *argv, *env;
@property (copy) void (^onState)(void);   // it became ready, or has gone
@property (readonly) BOOL ready, gone, isUsed;   // used: apps it forked are running
@property NSDate *lastUsed;
@end

@implementation SRTemplate {
  pid_t _pid;
  mach_port_t _port, _commands;
  dispatch_source_t _messages, _exit;
  NSUInteger _argc, _variables;
  NSDictionary<NSString *, NSString *> *_files;   // what it was loaded from, as it was then
  NSDate *_started;
  NSMutableDictionary<NSNumber *, void (^)(int)> *_apps;   // by pid: running forks
  BOOL _retired;
}

- (instancetype)initWithArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env bootstrap:(mach_port_t)bootstrap {
  if (!(self = [super init])) {
    return nil;
  }
  _apps = [NSMutableDictionary dictionary];
  _started = _lastUsed = NSDate.date;
  _argv = argv;
  _env = env;
  NSMutableArray *vars = [NSMutableArray arrayWithObject:@SR_TEMPLATE_VARIABLE "=1"];
  for (NSString *kv in env) {
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="]) {
      NSString *libs = [kv substringFromIndex:22];
      NSString *dir = [[libs componentsSeparatedByString:@":"].firstObject stringByDeletingLastPathComponent];
      [vars addObject:[NSString stringWithFormat:@"DYLD_INSERT_LIBRARIES=%@/template.dylib:%@", dir, libs]];
    } else {
      [vars addObject:kv];
    }
  }
  for (NSUInteger i = 0; i < kSpareVariables; i++) {
    [vars addObject:[NSString stringWithFormat:@"SKYROOM_SPARE_%lu=", i]];
  }
  _argc = argv.count;
  _variables = vars.count;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &_port);
  mach_port_insert_right(mach_task_self(), _port, _port, MACH_MSG_TYPE_MAKE_SEND);
  mach_port_limits_t limits = { .mpl_qlimit = MACH_PORT_QLIMIT_MAX };
  mach_port_set_attributes(mach_task_self(), _port, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
  int null = open("/dev/null", O_RDWR | O_CLOEXEC), fds[3] = { null, null, null };
  int error = SRSpawn(argv, vars, @"/", _port, bootstrap, fds, -1, YES, &_pid);
  close(null);
  if (error) {
    mach_port_destruct(mach_task_self(), _port, -1, 0);
    return nil;
  }
  __weak SRTemplate *weakSelf = self;
  _messages = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, _port, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_messages, ^{
    [weakSelf drain];
  });
  mach_port_t port = _port;
  dispatch_source_set_cancel_handler(_messages, ^{
    mach_port_destruct(mach_task_self(), port, -1, 0);
  });
  dispatch_resume(_messages);
  _exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, _pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_exit, ^{
    [weakSelf died];
  });
  dispatch_resume(_exit);
  return self;
}

- (NSArray<NSString *> *)inserted {
  for (NSString *kv in _env) {
    if ([kv hasPrefix:@"DYLD_INSERT_LIBRARIES="]) {
      return [[kv substringFromIndex:22] componentsSeparatedByString:@":"];
    }
  }
  return @[];
}

- (void)drain {
  union {
    mach_msg_header_t h;
    sr_template_ready_msg_t ready;
    sr_template_app_msg_t app;
    char buf[512];
  } m;
  while (!_gone && mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, _port, 0, 0) == KERN_SUCCESS) {
    if (m.h.msgh_id == SR_MSG_TEMPLATE_READY && !_commands) {
      _commands = m.ready.commands.name;
      NSMutableDictionary *files = [NSMutableDictionary dictionary];
      const char *paths = m.ready.files.address, *end = paths + m.ready.files.size;
      for (const char *p = paths; p < end; p += strlen(p) + 1) {
        // the folder too: a library put into it can come before the one that was found elsewhere
        for (NSString *path in @[ @(p), @(p).stringByDeletingLastPathComponent ]) {
          files[path] = ChangedSince(_started, path) ? @"changed while it loaded" : Stamp(path);
        }
      }
      vm_deallocate(mach_task_self(), (vm_address_t)m.ready.files.address, m.ready.files.size);
      for (NSString *library in self.inserted) {
        if (!files[library]) {
          NSString *stamp = Stamp(library);
          files[library] = stamp.length && ChangedSince(_started, library) ? @"changed while it loaded" : stamp;
        }
      }
      _files = files;
      _ready = YES;
      if (self.onState) {
        self.onState();
      }
    } else if (m.h.msgh_id == SR_MSG_TEMPLATE_EXIT) {
      NSNumber *pid = @(m.app.pid);
      void (^exited)(int) = _apps[pid];
      _apps[pid] = nil;
      if (exited) {
        exited(m.app.status);
      }
      [self quitIfDone];
    } else {
      mach_msg_destroy(&m.h);
    }
  }
}

- (void)died {
  if (_gone) {
    return;
  }
  [self drain];
  int status;
  waitpid(_pid, &status, 0);
  _gone = YES;
  _ready = NO;
  dispatch_source_cancel(_exit);
  dispatch_source_cancel(_messages);
  if (_commands) {
    mach_port_deallocate(mach_task_self(), _commands);
  }
  // its apps go on without it, but nobody can tell how they end
  NSDictionary<NSNumber *, void (^)(int)> *apps = _apps;
  _apps = nil;
  [apps enumerateKeysAndObjectsUsingBlock:^(NSNumber *pid, void (^exited)(int), BOOL *stop) {
    dispatch_source_t exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid.intValue, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(exit, ^{
      dispatch_source_cancel(exit);
      exited(0);
    });
    dispatch_resume(exit);
  }];
  if (self.onState) {
    self.onState();
  }
}

- (BOOL)isCurrent {
  for (NSString *path in _files) {
    if (![Stamp(path) isEqualToString:_files[path]]) {
      return NO;
    }
  }
  return YES;
}

// No more launches: it goes once the apps it forked have, whose parent it is.
- (void)retire {
  _retired = YES;
  [self quitIfDone];
}
- (void)quitIfDone {
  if (_retired && !_apps.count && !_gone) {
    kill(_pid, SIGKILL);
  }
}

- (pid_t)launchArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env cwd:(NSString *)cwd session:(mach_port_t)session
          bootstrap:(mach_port_t)bootstrap fds:(const int[3])fds onExit:(void (^)(int))onExit {
  if (!_ready || argv.count != _argc || env.count > _variables) {
    return 0;
  }
  NSMutableData *strings = [NSMutableData data];
  for (NSString *s in [[argv arrayByAddingObjectsFromArray:env] arrayByAddingObject:cwd ?: @""]) {
    [strings appendBytes:s.UTF8String length:strlen(s.UTF8String) + 1];
  }
  mach_port_t reply;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply);
  union {
    sr_template_launch_msg_t m;
    sr_template_app_msg_t answer;
    char buf[512];
  } u = { .m = {
    .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE) | MACH_MSGH_BITS_COMPLEX, .msgh_size = sizeof u.m,
           .msgh_remote_port = _commands, .msgh_local_port = reply, .msgh_id = SR_MSG_TEMPLATE_LAUNCH },
    .b = { 6 },
    .session = { .name = session, .disposition = MACH_MSG_TYPE_COPY_SEND, .type = MACH_MSG_PORT_DESCRIPTOR },
    .bootstrap = { .name = bootstrap, .disposition = MACH_MSG_TYPE_COPY_SEND, .type = MACH_MSG_PORT_DESCRIPTOR },
    .strings = { .address = strings.mutableBytes, .size = (mach_msg_size_t)strings.length, .copy = MACH_MSG_VIRTUAL_COPY, .type = MACH_MSG_OOL_DESCRIPTOR },
    .argc = (uint32_t)argv.count, .envc = (uint32_t)env.count,
  } };
  for (int i = 0; i < 3; i++) {
    mach_port_t port = MACH_PORT_NULL;
    fileport_makeport(fds[i] >= 0 ? fds[i] : i, &port);
    u.m.fds[i] = (mach_msg_port_descriptor_t){ .name = port, .disposition = MACH_MSG_TYPE_MOVE_SEND, .type = MACH_MSG_PORT_DESCRIPTOR };
  }
  kern_return_t kr = mach_msg(&u.m.h, MACH_SEND_MSG | MACH_RCV_MSG | MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT, sizeof u.m, sizeof u, reply, 5000, 0);
  mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
  if (kr || u.answer.h.msgh_id != SR_MSG_TEMPLATE_LAUNCHED || !u.answer.pid) {
    if (kr) {   // stuck: an app it may yet fork has lost its session, so it must not
      [self retire];
      kill(_pid, SIGKILL);
    }
    return 0;
  }
  _lastUsed = NSDate.date;
  _apps[@(u.answer.pid)] = [onExit copy];
  return u.answer.pid;
}

- (void)forget:(pid_t)app {
  _apps[@(app)] = nil;
  [self quitIfDone];
}
- (BOOL)isUsed {
  return _apps.count > 0;
}
@end

@implementation SRTemplates {
  NSMutableDictionary<NSString *, SRTemplate *> *_templates;
  NSMutableDictionary<NSString *, NSMutableArray<void (^)(SRTemplate *)> *> *_waiting;
  NSMutableDictionary<NSString *, NSString *> *_hopeless;   // no template came of it: the executable's stamp then
  NSMutableSet<SRTemplate *> *_retired;
  NSUInteger _most;
  NSTimer *_expiry;
  dispatch_source_t _pressure;
}

- (instancetype)initWithMost:(NSUInteger)most {
  if ((self = [super init])) {
    _most = most;
    _templates = [NSMutableDictionary dictionary];
    _waiting = [NSMutableDictionary dictionary];
    _hopeless = [NSMutableDictionary dictionary];
    _retired = [NSMutableSet set];
    __weak SRTemplates *weakSelf = self;
    _expiry = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *t) {
      [weakSelf trimTo:most idle:kIdle];
    }];
    _pressure = dispatch_source_create(DISPATCH_SOURCE_TYPE_MEMORYPRESSURE, 0, DISPATCH_MEMORYPRESSURE_CRITICAL, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_pressure, ^{
      [weakSelf trimTo:0 idle:0];
    });
    dispatch_resume(_pressure);
  }
  return self;
}

- (void)retire:(SRTemplate *)t {
  [_templates removeObjectForKey:t.key];
  [_retired addObject:t];   // it still reports the exits of its apps
  __weak SRTemplates *weakSelf = self;
  __weak SRTemplate *weakTemplate = t;
  t.onState = ^{
    SRTemplates *me = weakSelf;
    SRTemplate *gone = weakTemplate;
    if (me && gone) {
      [me->_retired removeObject:gone];
    }
  };
  [t retire];
}

- (void)trimTo:(NSUInteger)most idle:(NSTimeInterval)idle {
  NSArray<SRTemplate *> *old = [_templates.allValues sortedArrayUsingComparator:^(SRTemplate *a, SRTemplate *b) {
    return [b.lastUsed compare:a.lastUsed];
  }];
  [old enumerateObjectsUsingBlock:^(SRTemplate *t, NSUInteger i, BOOL *stop) {
    if (t.ready && !t.isUsed && (i >= most || -t.lastUsed.timeIntervalSinceNow > idle)) {
      [self retire:t];
    }
  }];
}

- (void)templateForArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env bootstrap:(mach_port_t (^)(void))bootstrap
                   then:(void (^)(SRTemplate *))then {
  NSMutableArray *parts = [NSMutableArray arrayWithObjects:argv.firstObject, @(argv.count).stringValue, nil];
  for (NSString *kv in [env sortedArrayUsingSelector:@selector(compare:)]) {
    if (ReadBeforeFork(kv)) {
      [parts addObject:kv];
    }
  }
  NSString *key = [parts componentsJoinedByString:@"\n"], *executable = argv.firstObject;
  if (_waiting[key]) {
    [_waiting[key] addObject:[then copy]];
    return;
  }
  SRTemplate *t = _templates[key];
  if (t.ready && t.isCurrent) {
    then(t);
    return;
  }
  if (t) {
    [self retire:t];
  }
  if ([_hopeless[key] isEqualToString:Stamp(executable)]) {
    then(nil);
    return;
  }
  mach_port_t ns = bootstrap();
  t = ns ? [[SRTemplate alloc] initWithArgv:argv env:env bootstrap:ns] : nil;
  if (ns) {
    mach_port_deallocate(mach_task_self(), ns);
  }
  if (!t) {
    then(nil);
    return;
  }
  t.key = key;
  t.bootstrap = bootstrap;
  _templates[key] = t;
  _waiting[key] = [NSMutableArray arrayWithObject:[then copy]];
  __weak SRTemplates *weakSelf = self;
  __weak SRTemplate *weakTemplate = t;
  t.onState = ^{
    [weakSelf stateOf:weakTemplate changed:executable];
  };
  [self trimTo:_most idle:kIdle];
}

- (void)stateOf:(SRTemplate *)t changed:(NSString *)executable {
  if (!t) {
    return;
  }
  BOOL usable = t.ready && t.isCurrent;
  if (!usable) {
    if (t.gone) {
      [_templates removeObjectForKey:t.key];
    }
    if (!t.ready && _waiting[t.key]) {
      _hopeless[t.key] = Stamp(executable);
    }
  }
  NSArray<void (^)(SRTemplate *)> *waiting = _waiting[t.key];
  [_waiting removeObjectForKey:t.key];
  for (void (^then)(SRTemplate *) in waiting) {
    then(usable ? t : nil);
  }
}

- (void)renewIn:(NSString *)folder {
  NSString *inside = [folder.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
  for (SRTemplate *t in _templates.allValues) {
    if (t.ready && !t.isCurrent && [t.argv.firstObject.stringByResolvingSymlinksInPath hasPrefix:inside]) {
      [self templateForArgv:t.argv env:t.env bootstrap:t.bootstrap then:^(SRTemplate *renewed) {}];
      _templates[t.key].lastUsed = t.lastUsed;
    }
  }
}

- (void)removeAll {
  [self trimTo:0 idle:0];
}
@end
