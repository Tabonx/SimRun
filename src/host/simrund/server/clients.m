// clients.m — `simrun`'s requests, over the socket (server.h, simrund_proto.h).
#import "server.h"
#import "inspector/layers.h"
#import "session/scriptrun.h"

@implementation SRServer (Clients)
- (BOOL)startListening {
  char path[1024];
  simrund_socket_path(path, sizeof path);
  _socketPath = @(path);
  [NSFileManager.defaultManager createDirectoryAtPath:_socketPath.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  struct sockaddr_un a;
  if (simrund_socket_addr(path, &a)) {
    exit(2);
  }
  if (!simrund_serve(path)) {
    LOG(@"another instance is serving %s", path);
    return NO;
  }
  unlink(path);
  char stopped[1024];
  simrund_stopped_path(stopped, sizeof stopped);
  unlink(stopped);
  _listenFd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (bind(_listenFd, (struct sockaddr *)&a, sizeof a) || listen(_listenFd, SOMAXCONN)) {
    LOG(@"bind %s: %s", path, strerror(errno));
    return NO;
  }
  chmod(path, 0600);
  _listenSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, _listenFd, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_listenSource, ^{
    int c = accept(self->_listenFd, NULL, NULL);
    if (c >= 0) {
      [self readRequestFrom:c];
    }
  });
  dispatch_resume(_listenSource);
  LOG(@"serving %s", path);
  return YES;
}

NSString *SRString(NSDictionary *d, NSString *key) {
  id v = d[key];
  return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}
double SRSeconds(NSDictionary *d, NSString *key, double otherwise) {
  id v = d[key];
  return [v isKindOfClass:NSNumber.class] ? MAX([v doubleValue], 0) : otherwise;
}

// Sends `reply` to client `c` and closes the connection, off the main thread (a screenshot can be megabytes); then
// runs `then` on the main thread.
static void SendReply(int c, NSDictionary *reply, dispatch_block_t then) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    simrund_send(c, (__bridge CFDictionaryRef)reply, NULL, 0);
    close(c);
    if (then) {
      dispatch_async(dispatch_get_main_queue(), then);
    }
  });
}

- (void)readRequestFrom:(int)c {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    int fds[3] = { -1, -1, -1 }, nfds = 0;
    CFDictionaryRef req = simrund_recv(c, fds, &nfds);
    int f0 = fds[0], f1 = fds[1], f2 = fds[2];
    dispatch_async(dispatch_get_main_queue(), ^{
      int got[3] = { f0, f1, f2 };
      NSDictionary *d = CFBridgingRelease(req);
      NSString *action = [d[@"action"] isKindOfClass:NSString.class] ? d[@"action"] : nil;
      if ([action isEqual:@"run"] && nfds == 3 && ![d[@"detach"] isEqual:@YES]) {
        [self runRequest:d client:c fds:got];
        return;
      }
      for (int i = 0; i < nfds; i++) {
        close(got[i]);
      }
      if ([action isEqual:@"run"] && [d[@"detach"] isEqual:@YES]) {
        [self runDetached:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"relaunch"]) {
        [self relaunch:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"quit"]) {   // replies once the app has exited
        NSDictionary *err = nil;
        NSString *spec = SRString(d, @"instance");
        double unused = SRSeconds(d, @"ifUnused", 0);
        if (d[@"ifUnused"] && (unused <= 0 || !isfinite(unused) || CFGetTypeID((__bridge CFTypeRef)d[@"ifUnused"]) == CFBooleanGetTypeID())) {
          SendReply(c, SRError(@"usage", @"ifUnused must be a positive number of seconds."), nil);
          return;
        }
        SRRequest *r = unused > 0 ? [self instanceToLookAt:spec profile:nil error:&err]
                                  : [self instanceMatching:spec profile:SRString(d, @"profile") error:&err];
        if (!r) {
          SendReply(c, err, nil);
          return;
        }
        if (unused > 0 && (![spec isEqual:r.launchID] || r.client || r.session.watched || r.session.runsScript || r.inspectors || -r.lastUsed.timeIntervalSinceNow < unused)) {
          SendReply(c, SRError(@"in_use", @"This run is in use again."), nil);
          return;
        }
        [r afterExit:^{
          SendReply(c, @{ @"ok": @YES }, nil);
        }];
        if ([d[@"untold"] boolValue]) {
          [r.session terminateUntold];
        } else {
          [r.session terminate];
        }
        return;
      }
      if ([action isEqual:@"system"]) {
        [self systemRequest:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"conditions"]) {
        [self conditionsRequest:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"eval"]) {
        [self evalRequest:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"logs"]) {
        SRCrash *crash = [self endedInstanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile")].crash;
        void (^answer)(void) = ^{
          SendReply(c, [self logsRequest:d], nil);
        };
        if (crash) {
          [crash whenExplained:answer];
        } else {
          answer();
        }
        return;
      }
      if ([action isEqual:@"state"]) {
        [self stateRequest:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"pick"]) {
        [self pickRequest:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"inspect"]) {
        [self inspectRequest:d client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      if ([action isEqual:@"screenshot"] || [action isEqual:@"preview"]) {
        [self screenshotRequest:d preview:[action isEqual:@"preview"] client:[[SRClient alloc] initWithSocket:c]];
        return;
      }
      BOOL retires = [action isEqual:@"retire"];
      if (retires && self.inUse) {
        SendReply(c, SRError(@"in_use", @"SimRun is in use"), nil);
        return;
      }
      if (retires || [action isEqual:@"stop"]) {
        SendReply(c, @{ @"ok": @YES }, ^{
          LOG(@"stopped by a client");
          [self end];
        });
        return;
      }
      if (d) {
        SendReply(c, [self answer:action request:d], nil);
      } else {
        close(c);
      }
    });
  });
}

// A preview is a look from outside: it doesn't count as using the app.
- (void)screenshotRequest:(NSDictionary *)d preview:(BOOL)preview client:(SRClient *)client {
  NSDictionary *none = nil;
  SRRequest *r = preview ? [self instanceMatching:SRString(d, @"instance") profile:nil among:[self runningInstances] error:&none]
                         : [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&none];
  if (!r) {
    [client finish:none];
    return;
  }
  uint64_t drawn = r.session.drawnAt;
  if (preview && drawn && [d[@"since"] isEqual:@(drawn)]) {
    [client finish:@{ @"unchanged": @YES }];
    return;
  }
  double own = r.session.screenScale ?: 1, asked = preview ? SRSeconds(d, @"height", 600) / (r.session.screenSize.height ?: 600) : SRSeconds(d, @"scale", own);
  double scale = asked > 0 ? MIN(asked, own) : own;
  void (^take)(BOOL) = ^(BOOL gone) {
    if (gone || r.exitStatus) {
      [self tell:client goneApp:r when:@"before its picture was taken"];
      return;
    }
    [r.session takeScreenshot:preview ? @"public.jpeg" : @"public.png" scale:scale then:^(NSData *image) {
      [client finish:preview ? (image ? @{ @"jpeg": image, @"drawn": @(drawn) } : @{}) : image ? @{ @"png": image, @"scale": @(scale) }
                           : SRError(@"failed", @"%@ hasn't shown anything yet", r.title)];
    }];
  };
  // A manual clock stands still between scripts: what there is to see is what the last one left.
  if (preview || [d[@"now"] isEqual:@YES] || r.session.suspended || [r.env containsObject:@"CLOCK_RATE=manual"]) {
    take(NO);
  } else {
    [self whenSettled:r do:take];
  }
}

// Once nothing moves on the app's screen and no request is under way (app.waitForIdle()), or a second after that gives up:
// the main thread may be blocked.
- (void)whenSettled:(SRRequest *)r do:(void (^)(BOOL gone))block {
  __block BOOL done = NO;
  __block SRScriptRun *run = nil;
  void (^once)(BOOL) = ^(BOOL gone) {
    if (!done) {
      done = YES;
      run = nil;
      block(gone);
    }
  };
  run = [r.session runScript:@"await app.waitForIdle({ resume: true })" flags:0 output:^(NSString *key, NSString *text) {
    dispatch_async(dispatch_get_main_queue(), ^{
      once([key isEqual:@"gone"]);
    });
  }];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, run ? (int64_t)(([self longestWaitOf:r] + 1) * NSEC_PER_SEC) : 0), dispatch_get_main_queue(), ^{
    once(NO);
  });
}

// `run`: launch an app for a client, its output going to the client's terminal (`fds`).
- (void)runRequest:(NSDictionary *)d client:(int)c fds:(const int[3])fds {
  SRRequest *r = [SRRequest new];
  r.client = [[SRClient alloc] initWithSocket:c];
  r.fd0 = fds[0];
  r.fd1 = fds[1];
  r.fd2 = fds[2];
  NSString *err = [self prepareClientRun:r request:d];
  if (err) {
    LOG(@"launch failed: %@", err);
    [r.client finish:SRError(@"launch_failed", @"%@", err)];
    [r closeOutput];
    return;
  }
  __weak SRRequest *request = r;
  r.client.onGone = ^{   // Ctrl-C
    [request giveUp:@"Its simrun went away"];
  };
  [self prepare:r otherwise:^(SRRequest *other) {
    r.problem = [self whyNot:r besides:other];
    [self refuse:r];
  }];
}

// `pick`: answer the app's file picker (the one open, or the next within `timeout` s), or say what it asks for.
- (void)pickRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&err];
  if (!r) {
    [client finish:err];
    return;
  }
  pid_t pid = r.session.pid;
  NSArray *paths = [d[@"paths"] isKindOfClass:NSArray.class] ? d[@"paths"] : nil;
  for (id p in paths) {
    if (![p isKindOfClass:NSString.class] || ![p isAbsolutePath]) {
      [client finish:SRError(@"usage", @"Bad request")];
      return;
    }
  }
  if (!paths.count && ![d[@"cancel"] isEqual:@YES]) {   // what is open?
    NSDictionary *picker = [_docPicker pickerOfPid:pid];
    [client finish:picker ? @{ @"picker": picker } : @{}];
    return;
  }
  NSTimeInterval timeout = [d[@"timeout"] isKindOfClass:NSNumber.class] ? [d[@"timeout"] doubleValue] : 10;
  id token = [_docPicker pickForPid:pid paths:paths.count ? paths : nil timeout:timeout done:^(NSArray<NSString *> *chosen, NSString *why) {
    [client finish:chosen ? @{ @"chosen": chosen } : SRError(@"failed", @"%@", why ?: @"Not picked")];
  }];
  if (!token) {
    return;   // answered at once
  }
  // the client going away (Ctrl-C) withdraws its answer
  __weak SRDocumentPickerHost *picker = _docPicker;
  client.onGone = ^{
    [picker withdrawPick:token];
  };
  [r afterExit:^{
    [picker withdrawPick:token];
    [self tell:client goneApp:r when:@"before it opened a file picker"];
  }];
}

// `inspect`: the app's layer tree as text (and, with `png`, the Mac copy drawn as PNG, `3d` spread out in depth), then with `watch` a line per
// update until the client goes away. With `check`, the live copy's text and a fresh copy's, to compare: the app is
// asked for its whole tree again.
- (void)inspectRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  SRRequest *r = [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&err];
  if (!r) {
    [client finish:err];
    return;
  }
  __weak SRSession *s = r.session;   // it holds the observer, which holds finish
  __weak SRRequest *used = r;
  BOOL watch = [d[@"watch"] isEqual:@YES], png = [d[@"png"] isEqual:@YES], check = [d[@"check"] isEqual:@YES], explode = [d[@"3d"] isEqual:@YES];
  __block id token = nil;
  __block BOOL closed = NO;
  __block int stage = 0;   // 0: waiting for the tree; 1 (check): waiting for the fresh tree; 2: watching; 3 (at): waiting for the elements
  __block NSString *before = nil;
  void (^finish)(NSDictionary *) = ^(NSDictionary *last) {
    if (closed) {
      return;
    }
    closed = YES;
    used.inspectors--;
    [used askedFor];
    [s removeLayerObserver:token];
    token = nil;
    [client finish:last];
  };
  token = [s addLayerObserver:^(SRLayerMirror *m, NSDictionary *changes) {
    if (closed) {
      return;
    }
    if (!changes) {
      finish(SRError(@"app_exited", @"the app went away"));
      return;
    }
    if (stage == 0 && check) {
      before = m.treeDescription;
      stage = 1;
      [s resyncLayers];
      return;
    }
    if (stage == 1) {
      if ([changes[@"full"] isEqual:@YES]) {
        finish(@{ @"tree": m.treeDescription, @"before": before });
      }
      return;
    }
    if (stage == 0) {
      NSArray *at = [d[@"at"] isKindOfClass:NSArray.class] && [d[@"at"] count] == 2 ? d[@"at"] : nil;
      CGPoint point = CGPointMake([at.firstObject doubleValue], [at.lastObject doubleValue]);
      NSArray<NSNumber *> *there = at ? [m nodesAtPoint:point] : nil;
      NSMutableString *lines = [NSMutableString string];
      for (NSNumber *nid in there) {
        [lines appendFormat:@"%@\n", [m describeNode:nid]];
      }
      NSMutableDictionary *reply = [NSMutableDictionary dictionaryWithObject:at ? lines : m.treeDescription forKey:@"tree"];
      if ([d[@"layers"] isEqual:@YES]) {
        NSArray<NSDictionary *> *layers = m.layerList;
        NSMutableArray *listed = [NSMutableArray array];
        for (NSNumber *nid in there) {
          NSMutableDictionary *layer = [[layers filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"id == %@", nid]].firstObject mutableCopy];
          CGRect r = [m screenRectOfNode:nid];
          layer[@"screen"] = @{ @"x": @(r.origin.x), @"y": @(r.origin.y), @"width": @(r.size.width), @"height": @(r.size.height) };
          [listed addObject:layer];
        }
        reply[@"layers"] = at ? listed : layers;
      }
      if (png) {
        NSData *data = explode ? [SRLayerScene PNGOfMirror:m size:CGSizeMake(1400, 1400)] : [m PNGWithScale:2];
        if (data) {
          reply[@"png"] = data;
        }
      }
      if (at) {
        stage = 3;
        SRElementsAt(s, point, ^(NSArray *elements, NSString *text) {
          reply[@"elements"] = elements;
          reply[@"tree"] = [lines stringByAppendingFormat:@"%@\n", text];
          finish(reply);
        });
        return;
      }
      if (!watch) {
        finish(reply);
        return;
      }
      stage = 2;
      [client send:reply];
      return;
    }
    if (stage == 2 && changes.count) {
      [client send:@{ @"changes": [m describeChanges:changes] }];
    }
  }];
  if (!token) {
    [client finish:r.session.usable ? SRError(@"failed", @"%@ can't be inspected (launched with SCRIPT_DISABLE)", r.title)
                                  : SRError(@"timeout", @"%@ is still launching", r.title)];
    return;
  }
  r.inspectors += !closed;
  // the client going away (Ctrl-C on --watch) stops it
  client.onGone = ^{
    finish(nil);
  };
}

// Fills in `r` from a client's `run` request: the app, its profile, runtime and device, and its environment (the
// client's, with the simulator environment for those). Returns why it can't run, or nil.
- (NSString *)prepareClientRun:(SRRequest *)r request:(NSDictionary *)d {
  NSArray *argv = d[@"argv"];
  if (![argv isKindOfClass:NSArray.class] || !argv.count) {
    return @"Nothing to run";
  }
  for (id a in argv) {
    if (![a isKindOfClass:NSString.class]) {
      return @"Bad request";
    }
  }
  NSMutableDictionary *again = [d mutableCopy];
  again[@"replaces"] = again[@"data"] = nil;
  r.request = again;
  r.cwd = SRString(d, @"cwd") ?: @"/";
  NSString *target = argv.firstObject;
  if (!target.absolutePath) {
    target = [r.cwd stringByAppendingPathComponent:target];
  }
  target = target.stringByStandardizingPath;
  BOOL dir = NO;
  if (![NSFileManager.defaultManager fileExistsAtPath:target isDirectory:&dir]) {
    return [NSString stringWithFormat:@"No such file: %@", target];
  }
  NSString *exe = target;
  if (dir) {
    if (![target.pathExtension isEqualToString:@"app"]) {
      return [NSString stringWithFormat:@"Not an app or an executable: %@", target];
    }
    NSString *problem = [SRAppInfo problemWithAppAtPath:target];
    if (problem) {
      return problem;
    }
    r.appPath = target;
    SRAppInfo *info = [SRAppInfo infoWithPath:target];
    exe = info.executablePath;
    if (info.runsAsCopy) {
      r.copiedApp = target;
    }
  } else if ([target.stringByDeletingLastPathComponent.pathExtension isEqualToString:@"app"]) {
    r.appPath = target.stringByDeletingLastPathComponent;
  }
  if (r.appPath) {
    SRAppInfo *info = [SRAppInfo infoWithPath:r.appPath];
    r.title = info.name;
    r.bundleID = info.bundleIdentifier.length ? info.bundleIdentifier : nil;
  }
  else {
    r.title = exe.lastPathComponent;
  }
  r.argv = [@[ exe ] arrayByAddingObjectsFromArray:[argv subarrayWithRange:NSMakeRange(1, argv.count - 1)]];

  NSString *err = [SREnvironment problemWithProfileName:SRString(d, @"profile")];
  if (err) {
    return err;
  }
  r.profile = [SREnvironment profile:SRString(d, @"profile") of:r.identifier];
  r.headless = [d[@"headless"] isEqual:@YES];
  r.opening = r.headless ? SROpeningNone : SRIsPerson(d[@"caller"] ?: r.owner) ? SROpeningFront : SROpeningBehind;
  r.withWatchApp = [d[@"withWatchApp"] isEqual:@YES];
  for (NSString *p in [d[@"writable"] isKindOfClass:NSArray.class] ? d[@"writable"] : @[]) {
    if (![p isKindOfClass:NSString.class] || !p.absolutePath) {
      return @"Bad request";
    }
  }
  r.writable = d[@"writable"];
  if ([d[@"pick"] isKindOfClass:NSArray.class]) {
    NSMutableArray *presets = [NSMutableArray array];
    for (NSString *p in d[@"pick"]) {
      if (![p isKindOfClass:NSString.class]) {
        return @"Bad request";
      }
      NSString *path = (p.absolutePath ? p : [r.cwd stringByAppendingPathComponent:p]).stringByStandardizingPath;
      if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
        return [NSString stringWithFormat:@"No such file (--pick): %@", path];
      }
      [presets addObject:path];
    }
    r.pickPresets = presets;
  }
  NSString *rtSpec = SRString(d, @"runtime"), *devSpec = SRString(d, @"device");
  SRPlatform platform = [SRAppInfo platformOfExecutable:exe];
  SRRuntime *rt = rtSpec ? [SREnvironment runtimeMatching:rtSpec platform:platform] : [SREnvironment defaultRuntimeForPlatform:platform];
  if (!rt && rtSpec) {
    return [NSString stringWithFormat:@"No installed %@ runtime matches \"%@\": simrun runtimes lists them, xcrun simctl runtime scan-and-mount mounts a missing one", platform, rtSpec];
  }
  if (!rt) {
    return [NSString stringWithFormat:@"%@ is a %@ app, and no %@ Simulator runtime is installed. If one is, mount it: xcrun simctl runtime scan-and-mount", r.title, platform, platform];
  }
  r.device = devSpec ? [SREnvironment deviceTypeWithIdentifier:devSpec runtime:rt] : [SREnvironment defaultDeviceTypeForRuntime:rt];
  if (devSpec && !r.device && !rtSpec) {
    for (SRRuntime *other in [SREnvironment installedRuntimesForPlatform:platform]) {
      if ((r.device = [SREnvironment deviceTypeWithIdentifier:devSpec runtime:other])) {
        rt = other;
        break;
      }
    }
  }
  r.runtimeRoot = rt.root;
  if (devSpec && !r.device) {
    return [NSString stringWithFormat:@"%@ has no device type \"%@\" (simrun devices --runtime %@ lists them)", rt.name, devSpec, rt.build];
  }
  NSMutableArray *env = [NSMutableArray array];
  if ([d[@"env"] isKindOfClass:NSArray.class]) {
    for (id kv in d[@"env"]) {
      if ([kv isKindOfClass:NSString.class]) {
        [env addObject:kv];
      }
    }
  }
  NSMutableDictionary *vars = [NSMutableDictionary dictionary];
  [vars addEntriesFromDictionary:[d[@"variables"] isKindOfClass:NSDictionary.class] ? d[@"variables"] : @{}];
  [vars addEntriesFromDictionary:SRLaunchVariables(d) ?: @{}];
  r.env = [self environmentFrom:env for:r extraLibrary:SRString(d, @"insert") overrides:vars];
  return [self readDataOf:r from:d[@"data"]];
}
- (NSString *)readDataOf:(SRRequest *)r from:(NSDictionary *)data {
  if (!data) {
    return nil;
  }
  if (![data isKindOfClass:NSDictionary.class] || (data[@"ends"] && ![data[@"ends"] isKindOfClass:NSArray.class])) {
    return @"Bad request";
  }
  NSString *name = SRString(data, @"state");
  r.data = name ? SRStateNamed(name, r.identifier) : @{ @"id": r.identifier };
  r.ends = data[@"ends"];
  return r.data ? nil : [NSString stringWithFormat:@"%@ has no state \"%@\" any more", r.title, name];
}

// ---------------------------------------------------------------- client queries
- (NSDictionary *)describeInstance:(SRRequest *)r {
  NSMutableDictionary *m = [@{ @"pid": @(r.pid), @"title": r.title ?: @"", @"executable": r.argv.firstObject ?: @"",
                               @"runtime": [SRRuntime runtimeAtRoot:r.runtimeRoot].name ?: r.runtimeRoot ?: @"",
                               @"ready": @(r.session.isReady) } mutableCopy];
  if (r.appPath) {
    m[@"app"] = r.appPath;
  }
  if (r.bundleID) {
    m[@"bundleID"] = r.bundleID;
  }
  if (r.profile) {
    m[@"profile"] = r.profile;
  }
  m[@"launchID"] = r.launchID;
  m[@"cwd"] = SRString(r.request, @"cwd");
  m[@"attached"] = @(r.client != nil);
  m[@"owner"] = r.owner ?: SR_OWN;
  m[@"by"] = r.byPerson ? @"person" : @"agent";
  m[@"watched"] = @(r.session.watched);
  m[@"started"] = r.started;
  m[@"lastUsed"] = r.session.runsScript || r.inspectors ? [NSDate date] : r.lastUsed;
  if (r.device.name) {
    m[@"device"] = r.device.name;
  }
  if (!r.session.windowOpen && (r.session.isReady || r.headless)) {
    m[@"headless"] = @YES;
  }
  if (r.session.suspended) {
    m[@"suspended"] = @YES;
  }
  m[@"log"] = r.logPath;
  return m;
}
- (NSArray<SRRequest *> *)runningInstances {
  NSMutableArray *a = [NSMutableArray array];
  for (SRRequest *r in _active) {
    if (r.session.pid > 0) {
      [a addObject:r];
    }
  }
  return a;
}

// "Showcase (pid 12), Showcase (pid 14, profile dark)"
static NSString *Named(NSArray<SRRequest *> *apps) {
  NSMutableArray *names = [NSMutableArray array];
  for (SRRequest *r in apps) {
    [names addObject:[NSString stringWithFormat:r.profile ? @"%@ (pid %d, profile %@)" : @"%@ (pid %d)", r.title, r.pid, r.profile]];
  }
  return [names componentsJoinedByString:@", "];
}

// The running instance `spec` names: a pid, a launch ID, or an app (its name, bundle ID, executable name or path); among those in
// `profile` if one is given ("default" too). Several matching instances are an error.
- (SRRequest *)instanceMatching:(NSString *)spec profile:(NSString *)profile error:(NSDictionary **)err {
  SRRequest *r = [self instanceToLookAt:spec profile:profile error:err];
  [r askedFor];
  return r;
}
- (SRRequest *)instanceFor:(NSDictionary *)d client:(SRClient *)client error:(NSDictionary **)err {
  if (!client.isPerson) {
    return [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:err];
  }
  SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:nil error:err];
  [r.session used];
  return r;
}
- (SRRequest *)instanceToLookAt:(NSString *)spec profile:(NSString *)profile error:(NSDictionary **)err {
  NSDictionary *why = nil;
  SRRequest *r = [self instanceMatching:spec profile:profile among:[self runningInstances] error:&why];
  SRRequest *ended = r || ![why[@"code"] isEqual:@"no_such_app"] ? nil : [self endedInstanceMatching:spec profile:profile];
  if (ended) {
    NSMutableDictionary *d = [[self describeExit:ended] mutableCopy];
    [d addEntriesFromDictionary:SRError(@"app_exited", @"%@ isn't running: it %@", ended.title, d[@"exit"][@"reason"])];
    why = d;
  }
  if (err) {
    *err = why;
  }
  return r;
}
- (SRRequest *)instanceMatching:(NSString *)spec profile:(NSString *)profile among:(NSArray<SRRequest *> *)instances error:(NSDictionary **)err {
  NSDictionary *__autoreleasing ignored;
  err = err ? err : &ignored;
  if (!spec) {
    *err = SRError(@"usage", @"Which app? Give a pid or an app (simrun list shows them)");
    return nil;
  }
  BOOL byPid = [spec rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
  NSString *want = [SREnvironment normalizedProfile:profile];
  NSMutableArray<SRRequest *> *found = [NSMutableArray array];
  for (SRRequest *r in instances) {
    if (profile && ![SREnvironment profile:r.profile isProfile:want]) {
      continue;
    }
    NSString *exe = r.argv.firstObject;
    BOOL match = byPid ? r.pid == spec.intValue
                       : [r.launchID isEqualToString:spec] || [r.title caseInsensitiveCompare:spec] == NSOrderedSame ||
                         (r.bundleID && [r.bundleID caseInsensitiveCompare:spec] == NSOrderedSame) ||
                         [exe.lastPathComponent isEqualToString:spec] || [exe isEqualToString:spec] || [r.appPath isEqualToString:spec.stringByStandardizingPath];
    if (match) {
      [found addObject:r];
    }
  }
  if (found.count == 1) {
    return found[0];
  }
  NSString *where = profile ? [NSString stringWithFormat:@" in profile %@", want ?: @"default"] : @"";
  if (!found.count) {
    *err = SRError(@"no_such_app", @"No running app matches \"%@\"%@. %@", spec, where,
                   instances.count ? [@"There are: " stringByAppendingString:Named(instances)] : @"None is running: simrun run --detach <App.app> starts one");
  } else {
    *err = SRError(@"ambiguous_app", @"%@ is running %lu times%@: %@. Give a pid%@", spec, (unsigned long)found.count, where,
                   Named(found), profile ? @"" : @" or --profile");
  }
  return nil;
}

// A simrun from before `owner` doesn't say who asks, and means the front.
static BOOL AsksForFront(NSDictionary *d) {
  return !d[@"owner"] || SRIsPerson(SRString(d, @"owner"));
}

// The reply to a request that needs no waiting.
- (NSDictionary *)answer:(NSString *)action request:(NSDictionary *)d {
  NSString *err = nil;
  if ([action isEqual:@"remote"]) {
    if (!_remote) {
      return SRError(@"failed", @"This SimRun was built without remote control (make REMOTE=0)");
    }
    id enable = d[@"enable"];
    if ([enable isKindOfClass:NSNumber.class] && ![_remote setEnabled:[enable boolValue] error:&err]) {
      return SRError(@"failed", @"%@", err ?: @"failed");
    }
    [self scheduleIdleCheck];
    if ([d[@"reset"] boolValue] && _remote.enabled) {
      [_remote resetAccessKey];
    }
    if (!_remote.enabled) {
      return @{ @"enabled": @NO, @"port": @(_remote.port) };
    }
    return @{ @"enabled": @YES, @"port": @(_remote.port), @"link": _remote.link, @"localLink": _remote.localLink,
              @"viewers": @(_remote.viewerCount) };
  }
  if ([action isEqual:@"list"]) {
    NSMutableArray *list = [NSMutableArray array];
    for (SRRequest *r in [self runningInstances]) {
      [list addObject:[self describeInstance:r]];
    }
    char runs[1024];
    simrund_runs_dir(runs, sizeof runs);
    return @{ @"instances": list, @"runs": @(runs), @"protocol": @SIMRUND_PROTOCOL };
  }
  if ([action isEqual:@"front"]) {
    NSDictionary *none = nil;
    SRRequest *r = [self instanceToLookAt:SRString(d, @"instance") profile:SRString(d, @"profile") error:&none];
    if (r && !r.session.canOpenWindow) {
      return SRError(@"failed", @"%@ hasn't shown anything yet", r.title);
    }
    SRSession *left = nil;
    for (SRRequest *ended in _ended) {
      left = [ended.launchID isEqual:d[@"instance"]] ? ended.endedSession : left;
    }
    [r.session ?: left openWindow:AsksForFront(d) ? SROpeningFront : SROpeningBehind];
    [self appsChanged];
    return r || left.windowOpen ? @{ @"ok": @YES } : none;
  }
  if ([action isEqual:@"webinspector"]) {
    NSDictionary *none = nil;
    SRRequest *r = [self instanceMatching:SRString(d, @"instance") profile:SRString(d, @"profile") error:&none];
    if (!r) {
      return none;
    }
    mach_port_t daemon = SRSimnsLookUp(_simns[r.runtimeRoot].control, "com.apple.webinspector");
    if (!daemon) {
      return SRError(@"failed", @"This runtime has no web inspector");
    }
    mach_port_deallocate(mach_task_self(), daemon);
    char path[1024];
    simrund_webinspector_path([SRRuntime runtimeAtRoot:r.runtimeRoot].build.UTF8String, path, sizeof path);
    return @{ @"socket": @(path) };
  }
  if ([action isEqual:@"profiles"] && (d[@"delete"] || d[@"copy"])) {
    return [self changeProfilesRequest:d];
  }
  if ([action isEqual:@"profiles"]) {
    NSArray *ids = [SREnvironment containerIdentifiers];
    if (SRString(d, @"app")) {
      NSDictionary *none = nil;
      NSString *ident = [self identifierOf:SRString(d, @"app") error:&none];
      if (!ident) {
        return none;
      }
      ids = @[ ident ];
    }
    NSMutableArray *apps = [NSMutableArray array];
    for (NSString *ident in ids) {
      [apps addObject:@{ @"id": ident, @"profiles": [SREnvironment profilesForIdentifier:ident] }];
    }
    return @{ @"apps": apps };
  }
  if ([action isEqual:@"runtimes"]) {
    SRRuntime *current = [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot];
    NSMutableArray *list = [NSMutableArray array];
    BOOL listed = NO;
    NSArray<SRRuntime *> *all = [SREnvironment.installedRuntimes
        arrayByAddingObjectsFromArray:[SREnvironment installedRuntimesForPlatform:SRPlatformWatchOS]];
    NSString *watch = [SREnvironment defaultRuntimeForPlatform:SRPlatformWatchOS].build;
    for (SRRuntime *rt in all) {
      BOOL ios = [rt.platform isEqualToString:SRPlatformIOS], cur = [rt.build isEqualToString:ios ? current.build : watch];
      listed |= cur && ios;
      [list addObject:@{ @"name": rt.name, @"version": rt.version, @"build": rt.build, @"root": rt.root, @"current": @(cur),
                         @"platform": rt.platform }];
    }
    if (current && !listed) {   // SIMRUN_RUNTIME_ROOT outside the installed ones
      [list addObject:@{ @"name": current.name, @"version": current.version, @"build": current.build, @"root": current.root, @"current": @YES }];
    }
    return @{ @"runtimes": list };
  }
  if ([action isEqual:@"devices"]) {
    NSString *spec = SRString(d, @"runtime");
    SRRuntime *rt = !spec ? [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot]
                          : [SREnvironment runtimeMatching:spec] ?: [SREnvironment runtimeMatching:spec platform:SRPlatformWatchOS];
    if (!rt) {
      return SRError(@"failed", @"No installed runtime matches \"%@\": simrun runtimes lists them, xcrun simctl runtime scan-and-mount mounts a missing one", spec);
    }
    SRDeviceType *def = [SREnvironment defaultDeviceTypeForRuntime:rt];
    NSMutableArray *list = [NSMutableArray array];
    for (SRDeviceType *t in [SREnvironment deviceTypesForRuntime:rt]) {
      [list addObject:@{ @"identifier": t.identifier, @"name": t.name, @"width": @(t.screenWidth), @"height": @(t.screenHeight),
                         @"scale": @(t.screenScale), @"default": @([t.identifier isEqualToString:def.identifier]) }];
    }
    return @{ @"runtime": rt.name, @"devices": list };
  }
  if ([action isEqual:@"status"]) {
    return @{ @"pid": @(getpid()), @"runtime": [SRRuntime runtimeAtRoot:SREnvironment.runtimeRoot].name ?: SREnvironment.runtimeRoot ?: @"",
              @"instances": @([self runningInstances].count), @"protocol": @SIMRUND_PROTOCOL };
  }
  return SRError(@"failed", @"Unknown request \"%@\" (is SimRun older than this simrun?)", action ?: @"");
}
@end
