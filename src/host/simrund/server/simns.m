// simns.m — a simns per runtime in use, and the Mac-side services each one publishes to its apps (server.h).
#import "server.h"
#include "loading.h"

@implementation SRServer (Simns)
// The simns for `root`, started if there is none yet; nil if it can't be started. It is usable once it has said hello
// (`control` set); requests for it wait in _pending until then.
- (SRSimns *)simnsForRoot:(NSString *)root {
  if (!root.length) {
    return nil;
  }
  SRSimns *ns = _simns[root];
  if (ns) {
    return ns;
  }
  ns = [SRSimns new];
  ns.root = root;
  mach_port_t ctl;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &ctl);
  mach_port_insert_right(mach_task_self(), ctl, ctl, MACH_MSG_TYPE_MAKE_SEND);
  ns.ctlPort = ctl;
  ns.ctlSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, ctl, 0, dispatch_get_main_queue());
  __weak SRServer *weakSelf = self;
  __weak SRSimns *weakNS = ns;
  dispatch_source_set_event_handler(ns.ctlSource, ^{
    [weakSelf drainControlOf:weakNS];
  });
  dispatch_source_set_cancel_handler(ns.ctlSource, ^{
    mach_port_destruct(mach_task_self(), ctl, -1, 0);
  });
  dispatch_resume(ns.ctlSource);

  NSString *simns = [SREnvironment simnsPathForPlatform:[SRRuntime runtimeAtRoot:root].platform ?: SRPlatformIOS];
  NSMutableDictionary *vars = [[SREnvironment simulatorVariablesForRoot:root] mutableCopy];
  vars[@"SIMNS_HOST_SLOT"] = @"0";
  vars[@"SIMNS_SIMBOX"] = SREnvironment.simboxPath;
  char webInspector[1024];
  simrund_webinspector_path([SRRuntime runtimeAtRoot:root].build.UTF8String ?: "", webInspector, sizeof webInspector);
  vars[@"SIMRUN_WEBINSPECTOR"] = @(webInspector);
  // wcd, the WatchConnectivity daemon, gets SimRun's answers to what it asks LaunchServices and Carousel (pairing.h);
  // storekitd and iconservicesagent find the XPC services they need (src/sim/shims/xpcservices), and storekitd the apps
  // (src/sim/shims/storekitd);
  // contactsd and assetsd are told that the apps may use the contacts and photos (src/sim/shims/tccd);
  // lsd takes the database of the runtime's apps from the Mac's copy (src/sim/shims/lsd);
  // containermanagerd doesn't delete apps' data containers, which it has no record of, as orphans (src/sim/shims/containermanagerd)
  SRPlatform platform = [SRRuntime runtimeAtRoot:root].platform ?: SRPlatformIOS;
  NSString *lib = [SREnvironment libraryDirectoryForPlatform:platform];
  NSDictionary<NSString *, NSArray *> *inserted = @{
    @"com.apple.wcd": @[ @"wcd" ], @"com.apple.containermanagerd": @[ @"containermanagerd" ],
    @"com.apple.cfprefsd.xpc.daemon": @[ @"cfprefsd" ], @"com.apple.locationd": @[ @"locationd" ], @"com.apple.lsd": @[ @"lsd" ],
    @"com.apple.storekitd": @[ @"xpcservices", @"storekitd" ], @"com.apple.contactsd": @[ @"tccd" ], @"com.apple.assetsd": @[ @"tccd" ],
    @"com.apple.webinspectord": @[ @"webinspectord" ], @"com.apple.sharingd": @[ @"sharingd" ], @"com.apple.iconservices.iconservicesagent": @[ @"xpcservices" ],
  };
  NSMutableArray<NSString *> *inserts = [NSMutableArray array];
  [inserted enumerateKeysAndObjectsUsingBlock:^(NSString *daemon, NSArray<NSString *> *names, BOOL *stop) {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    for (NSString *name in names) {
      [paths addObject:[lib stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"dylib"]]];
    }
    [inserts addObject:[NSString stringWithFormat:@"%@=%@", daemon, [paths componentsJoinedByString:@":"]]];
  }];
  vars[@"SIMNS_DAEMON_INSERT"] = [inserts componentsJoinedByString:@","];
  NSMutableArray *env = [NSMutableArray array];
  for (NSString *kv in [SREnvironment environment:[SREnvironment processEnvironment] withOverrides:vars]) {
    if (![kv hasPrefix:@"DYLD_INSERT_LIBRARIES="]) {
      [env addObject:kv];
    }
  }
  char **cenv = calloc(env.count + 1, sizeof(char *));
  for (NSUInteger i = 0; i < env.count; i++) {
    cenv[i] = (char *)[env[i] UTF8String];
  }
  char *argv[] = { (char *)simns.UTF8String, "--serve", NULL };
  mach_port_t reg[1] = { ctl };
  mach_ports_register(mach_task_self(), reg, 1);   // simns finds us in slot 0 and says hello
  // simns (and the daemons it starts) get our stdio and none of our other descriptors
  posix_spawnattr_t at;
  posix_spawnattr_init(&at);
  posix_spawnattr_setflags(&at, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETPGROUP);   // -simnsDied:
  sigset_t signals;   // not the ones we ignore: SIGTERM ends it
  sigfillset(&signals);
  posix_spawnattr_setsigdefault(&at, &signals);
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  for (int i = 0; i < 3; i++) {
    posix_spawn_file_actions_addinherit_np(&fa, i);
  }
  pid_t pid = 0;
  int r = SpawnLoadingFast(&pid, SREnvironment.simboxPath.fileSystemRepresentation, &fa, &at, argv, cenv);
  mach_ports_register(mach_task_self(), NULL, 0);
  posix_spawn_file_actions_destroy(&fa);
  posix_spawnattr_destroy(&at);
  free(cenv);
  if (r) {
    LOG(@"spawn %@: %s", simns, strerror(r));
    dispatch_source_cancel(ns.ctlSource);
    return nil;
  }
  ns.pid = pid;
  _simns[root] = ns;
  ns.exitSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(ns.exitSource, ^{
    [weakSelf simnsDied:weakNS];
  });
  dispatch_resume(ns.exitSource);
  LOG(@"simns pid %d (%@)", pid, [SRRuntime runtimeAtRoot:root].name ?: root);
  return ns;
}

// Without its simns a runtime has no services: its daemons, in simns's process group, and its apps are ended, and the next
// app launched on it starts afresh.
- (void)simnsDied:(SRSimns *)ns {
  if (!ns) {
    return;
  }
  int status = 0;
  waitpid(ns.pid, &status, 0);
  killpg(ns.pid, SIGKILL);
  LOG(@"simns (pid %d) died, status %d", ns.pid, status);
  [_simns removeObjectForKey:ns.root];
  dispatch_source_cancel(ns.exitSource);
  dispatch_source_cancel(ns.ctlSource);
  if (ns.control) {
    mach_port_deallocate(mach_task_self(), ns.control);
  }
  for (SRRequest *r in [_active copy]) {
    if ([r.runtimeRoot isEqualToString:ns.root]) {
      r.endedBecause = @"SimRun's helper simns died";
      [r.client send:@{ @"crash": @"SimRun's helper simns died, which ends the apps that used it\n" }];
      [r.session terminate];
    }
  }
  for (SRRequest *r in [_pending copy]) {
    if ([r.runtimeRoot isEqualToString:ns.root]) {
      [_pending removeObject:r];
      r.problem = @"SimRun's helper simns died while starting";
      [self launch:r];
    }
  }
  ns.control = MACH_PORT_NULL;
  [self tellWaiting:ns];
}

- (void)when:(SRSimns *)ns up:(dispatch_block_t)block {
  if (!ns || ns.control) {
    block();
    return;
  }
  ns.waiting = ns.waiting ?: [NSMutableArray array];
  [ns.waiting addObject:block];
}
- (void)tellWaiting:(SRSimns *)ns {
  NSArray<dispatch_block_t> *waiting = ns.waiting;
  ns.waiting = nil;
  for (dispatch_block_t block in waiting) {
    block();
  }
}

- (void)drainControlOf:(SRSimns *)ns {
  if (!ns) {
    return;
  }
  union {
    mach_msg_header_t h;
    simns_port_msg_t p;
    char buf[512];
  } m;
  while (mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, ns.ctlPort, 0, 0) == KERN_SUCCESS) {
    if (m.h.msgh_id != SIMNS_MSG_HELLO) {
      mach_msg_destroy(&m.h);
      continue;
    }
    ns.control = m.p.port.name;
    // host services, started once and published in every runtime's simns
    if (!_gpuStarted) {
      _gpuStarted = YES;
      if (srgpu_host_start(&_iosurfacePort, &_metalPort) != 0) {
        LOG(@"host GPU services failed to start");
      }
    }
    if (_iosurfacePort) {
      [self registerName:"com.apple.IOSurface.Remote" port:_iosurfacePort in:ns];
    }
    if (_metalPort) {
      [self registerName:"com.apple.metal.simulator" port:_metalPort in:ns];
    }
    if (!_pasteboard) {
      _pasteboard = [SRPasteboardHost new];
      _pasteboardPort = [_pasteboard start];
    }
    if (_pasteboardPort) {
      [self registerName:SRPB_SERVICE port:_pasteboardPort in:ns];
    } else {
      LOG(@"host pasteboard service failed to start");
    }
    if (!_docPicker) {
      __weak SRServer *weakSelf = self;
      _docPicker = [[SRDocumentPickerHost alloc] initWithAppForPid:^SRPickerApp *(pid_t pid) {
        SRServer *s = weakSelf;
        if (s) {
          for (SRRequest *r in s->_active) {
          if (r.session.pid == pid) {
            SRPickerApp *a = [SRPickerApp new];
            a.window = r.session.window;
            a.headless = !r.session.attended;
            a.presets = r.pickPresets;
            return a;
          }
          }
        }
        return nil;
      }];
      _docPickerPort = [_docPicker start];
    }
    if (_docPickerPort) {
      [self registerName:SRDP_SERVICE port:_docPickerPort in:ns];
    } else {
      LOG(@"host document picker service failed to start");
    }
    if (!_privacy) {
      _privacy = [SRPrivacyHost new];
      _privacyPort = [_privacy start];
    }
    if (_privacyPort) {
      [self registerName:SRPV_SERVICE port:_privacyPort in:ns];
    } else {
      LOG(@"host privacy service failed to start");
    }
    if (!_motion) {
      _motion = [SRMotionHost new];
      _motionPort = [_motion start];
    }
    if (_motionPort) {
      [self registerName:SRMO_SERVICE port:_motionPort in:ns];
    } else {
      LOG(@"host motion service failed to start");
    }
    if (!_camera) {
      _camera = [SRCameraHost new];
      _cameraPort = [_camera start];
    }
    if (_cameraPort) {
      [self registerName:SRCM_SERVICE port:_cameraPort in:ns];
    } else {
      LOG(@"host camera service failed to start");
    }
    if (!_audioPort) {
      [self lookUpHostAudio];
    }
    if (_audioPort) {
      [self registerName:"com.apple.audio.audiohald" port:_audioPort in:ns];
    }
    // the Mac's network, which the runtime's configd_sim copies
    mach_port_t configd = MACH_PORT_NULL;
    if (bootstrap_look_up(bootstrap_port, "com.apple.SystemConfiguration.configd", &configd) == KERN_SUCCESS) {
      [self registerName:"com.apple.SystemConfiguration.configd" port:configd in:ns];
      mach_port_deallocate(mach_task_self(), configd);
    }
    mach_msg_header_t ready = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof ready,
                                .msgh_remote_port = ns.control, .msgh_id = SIMNS_MSG_READY };
    mach_msg(&ready, MACH_SEND_MSG, sizeof ready, 0, 0, 0, 0);
    LOG(@"ready (%@)", [SRRuntime runtimeAtRoot:ns.root].name ?: ns.root);
    for (SRRequest *r in [_pending copy]) {
      if ([r.runtimeRoot isEqualToString:ns.root]) {
        [_pending removeObject:r];
        [self launchFromTemplate:r];
      }
    }
    [self tellWaiting:ns];
    [self pairDevices];
  }
}

// SimRun's iPhone (the simns of its own iOS runtime) and its Apple Watch (the first watchOS runtime's simns, which the
// first watch app starts) are paired once both are up (pairing.h).
- (void)pairDevices {
  SRSimns *phone = _simns[SREnvironment.runtimeRoot], *watch = nil;
  for (SRSimns *ns in _simns.allValues) {
    if (ns.control && [[SRRuntime runtimeAtRoot:ns.root].platform isEqualToString:SRPlatformWatchOS]) {
      watch = ns;
      break;
    }
  }
  if (!phone.control || !watch || _pairing.pairedWatchRoot) {
    return;
  }
  if (!_pairing) {
    _pairing = [SRPairing new];
  }
  SRPairDevice *p = [SRPairDevice new], *w = [SRPairDevice new];
  p.root = phone.root;
  p.control = phone.control;
  p.nsPort = [self newNamespaceIn:phone container:nil];
  w.root = watch.root;
  w.control = watch.control;
  w.nsPort = [self newNamespaceIn:watch container:nil];
  [_pairing pairPhone:p watch:w done:nil];
}

// The Mac's CoreAudio server (coreaudiod), which sim CoreAudio talks to directly, as in Simulator.app. When coreaudiod
// restarts, its old port dies: look the new one up and publish it again, so apps started after that have sound.
- (void)lookUpHostAudio {
  if (bootstrap_look_up(bootstrap_port, "com.apple.audio.audiohald", &_audioPort) != KERN_SUCCESS) {
    _audioPort = MACH_PORT_NULL;
    LOG(@"host audio service not found");
    return;
  }
  _audioDeath = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_SEND, _audioPort, DISPATCH_MACH_SEND_DEAD, dispatch_get_main_queue());
  mach_port_t dead = _audioPort;
  __weak SRServer *weakSelf = self;
  dispatch_source_set_event_handler(_audioDeath, ^{
    SRServer *s = weakSelf;
    if (!s) {
      return;
    }
    dispatch_source_cancel(s->_audioDeath);
    s->_audioDeath = nil;
    mach_port_deallocate(mach_task_self(), dead);
    s->_audioPort = MACH_PORT_NULL;
    LOG(@"host audio service went away");
    // coreaudiod comes back under launchd at once; give it a moment to check in
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
      SRServer *s = weakSelf;
      if (!s || s->_audioPort) {
        return;
      }
      [s lookUpHostAudio];
      if (s->_audioPort) {
        for (SRSimns *ns in s->_simns.allValues) {
          if (ns.control) {
            [s registerName:"com.apple.audio.audiohald" port:s->_audioPort in:ns];
          }
        }
      }
    });
  });
  dispatch_resume(_audioDeath);
}

- (void)registerName:(const char *)name port:(mach_port_t)port in:(SRSimns *)ns {
  simns_register_msg_t r = {0};
  r.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX;
  r.h.msgh_size = sizeof r;
  r.h.msgh_remote_port = ns.control;
  r.h.msgh_id = SIMNS_MSG_REGISTER;
  r.b.msgh_descriptor_count = 1;
  r.port.name = port;
  r.port.disposition = MACH_MSG_TYPE_COPY_SEND;
  r.port.type = MACH_MSG_PORT_DESCRIPTOR;
  r.flags = SIMNS_F_HOST_SIDE;
  strlcpy(r.name, name, sizeof r.name);
  mach_msg(&r.h, MACH_SEND_MSG, sizeof r, 0, 0, 0, 0);
}

// A fresh per-app namespace (send right) from `ns`, for an app in this data container.
- (mach_port_t)newNamespaceIn:(SRSimns *)ns container:(NSString *)container {
  if (!ns.control) {
    return MACH_PORT_NULL;
  }
  mach_port_t reply;
  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply);
  union {
    mach_msg_header_t h;
    simns_path_msg_t path;
    simns_port_msg_t p;
  } m = {0};
  strlcpy(m.path.path, container.fileSystemRepresentation ?: "", sizeof m.path.path);
  m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE);
  m.h.msgh_size = sizeof m.path;
  m.h.msgh_remote_port = ns.control;
  m.h.msgh_local_port = reply;
  m.h.msgh_id = SIMNS_MSG_NEW_NS;
  kern_return_t kr = mach_msg(&m.h, MACH_SEND_MSG | MACH_RCV_MSG | MACH_RCV_TIMEOUT, sizeof m.path, sizeof m, reply, 3000, 0);
  mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
  if (kr || m.h.msgh_id != SIMNS_MSG_NS_REPLY) {
    LOG(@"new namespace failed: %x", kr);
    return MACH_PORT_NULL;
  }
  return m.p.port.name;
}
@end
