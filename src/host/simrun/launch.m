// launch.m — `simrun run`, `relaunch` and `logs`.
#import "client.h"
#import "running/running.h"
#include <sys/wait.h>

extern char **environ;

// Puts `vars` into an environment (NAME=value), in the place of those it has.
void SetVariables(NSMutableArray<NSString *> *env, NSDictionary<NSString *, NSString *> *vars) {
  [env filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *e, NSDictionary *b) {
    return !vars[[e componentsSeparatedByString:@"="][0]];
  }]];
  [vars enumerateKeysAndObjectsUsingBlock:^(NSString *name, NSString *value, BOOL *stop) {
    [env addObject:[NSString stringWithFormat:@"%@=%@", name, value]];
  }];
}

NSDictionary *Opening(NSString *url) {
  return @{ @"name": @"openurl", @"args": @{ @"url": url } };
}

// The request `run`'s arguments make, or what is wrong with them. `capture`: the options it has on top, which stay in the
// request under these names; it chooses devices and settings itself.
NSString *RunRequest(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *capture, NSMutableDictionary **request) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  NSMutableDictionary *names = [@{ @"-p": @"profile", @"--profile": @"profile", @"-r": @"runtime", @"--runtime": @"runtime",
                                        @"-d": @"device", @"--device": @"device", @"--insert": @"insert",
                                        @"--headless": @"headless", @"--sandbox": @"sandbox", @"--mute": @"mute", @"--pick": @"pick",
                                        @"--mic": @"mic", @"--mic-loop": @"micLoop",
                                        @"--camera": @"camera", @"--camera-loop": @"cameraLoop",
                                        @"--with-watch-app": @"withWatchApp", @"--reload": @"reload", @"--set": @"set", @"--detach": @"detach",
                                        @"--wait-for": @"waitFor", @"--timeout": @"timeout", @"--open-url": @"openURL", @"--while": @"while" } mutableCopy];
  [names addEntriesFromDictionary:DeterminismOptions()];
  [names addEntriesFromDictionary:capture ?: @{}];
  NSString *err = ParseOptions(args, names,
                               [NSSet setWithObjects:@"--headless", @"--sandbox", @"--mute", @"--reload", @"--mic-loop", @"--camera-loop", @"--with-watch-app", @"--detach", nil],
                               [NSSet setWithObjects:@"--pick", @"--set", @"-d", @"--device", capture ? @"--only" : nil, nil],
                               YES, o, rest);
  if (err || !rest.count) {
    return err ?: @"which app? Give an .app";
  }
  const char *record = getenv("NETWORK_RECORD");
  if (capture && (o[@"record"] || (record && *record))) {
    return @"a capture doesn't record: record a run with simrun run --record <file.har>, then capture with --replay <file.har>";
  }
  for (NSString *arg in [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    if (names[arg] && ([arg hasPrefix:@"--"] || capture)) {
      fprintf(stderr, "simrun: %s comes after the app, so the app gets it. Options of simrun go before the app\n", arg.UTF8String);
    }
  }
  if (capture) {
    [o addEntriesFromDictionary:@{ @"detach": @YES, @"headless": @YES, @"mute": @YES }];
  }
  if (!o[@"detach"] && (o[@"waitFor"] || o[@"timeout"] || o[@"while"] || gJSON)) {
    return @"--wait-for, --timeout, --while and --json go with --detach: otherwise the output is the app's";
  }
  if (o[@"while"]) {
    pid_t pid = [o[@"while"] intValue];
    if (pid <= 1 || (kill(pid, 0) && errno == ESRCH)) {
      return [NSString stringWithFormat:@"--while takes the pid of a process that runs, as in --while $$; \"%@\" is none", o[@"while"]];
    }
    o[@"while"] = @(pid);
  }
  rest[0] = AbsolutePath(rest[0]);   // SimRun has its own working directory
  if (o[@"insert"]) {
    o[@"insert"] = AbsolutePath(o[@"insert"]);
  }
  for (NSUInteger i = 0; i < [o[@"pick"] count]; i++) {
    o[@"pick"][i] = AbsolutePath(o[@"pick"][i]);
  }
  const char *headless = getenv("SIMRUN_HEADLESS");   // for every run, e.g. in an agent's or CI's environment
  if (headless && *headless && strcmp(headless, "0")) {
    o[@"headless"] = @YES;
  }
  NSString *mic = o[@"mic"];
  BOOL micLoop = [o[@"micLoop"] isEqual:@YES];
  if (mic && ![mic isEqualToString:@"mac"] && ![mic isEqualToString:@"system"]) {
    mic = AbsolutePath(mic);
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:mic isDirectory:&dir] || dir) {
      return [NSString stringWithFormat:@"--mic takes mac, system or an audio file; there is no file at %@", mic];
    }
  } else if (micLoop) {
    return @"--mic-loop goes with --mic <audio file>";
  }
  NSString *cam = o[@"camera"];
  BOOL camLoop = [o[@"cameraLoop"] isEqual:@YES];
  if (cam && ![cam isEqualToString:@"mac"] && ![cam hasPrefix:@"mac:"]) {
    cam = AbsolutePath(cam);
    BOOL dir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:cam isDirectory:&dir] || dir) {
      return [NSString stringWithFormat:@"--camera takes mac, mac:<device> or an image/video file; there is no file at %@", cam];
    }
  } else if (camLoop) {
    return @"--camera-loop goes with --camera <video file>";
  }
  NSString *problem = nil, *settings = SettingsVariable(o[@"set"], &problem);
  if (problem) {
    return [@"--set: " stringByAppendingString:problem];
  }
  NSArray *devices = o[@"device"], *set = o[@"set"];
  o[@"device"] = devices.lastObject;
  NSMutableDictionary<NSString *, NSString *> *vars = [NSMutableDictionary dictionary];   // the app's own variables
  if ((err = DeterminismVariables(o, vars))) {
    return err;
  }
  vars[@"SANDBOX"] = [o[@"sandbox"] isEqual:@YES] ? @"1" : nil;
  vars[@"RELOAD"] = o[@"reload"] ? @"1" : nil;
  vars[@"SIMRUN_SETTINGS"] = settings;
  vars[@"AUDIO_MUTE"] = [o[@"mute"] isEqual:@YES] ? @"1" : nil;
  vars[@"AUDIO_INPUT"] = mic;
  vars[@"AUDIO_INPUT_LOOP"] = micLoop ? @"1" : nil;
  vars[@"CAMERA_INPUT"] = cam;
  vars[@"CAMERA_INPUT_LOOP"] = camLoop ? @"1" : nil;
  NSMutableArray *env = [NSMutableArray array];
  for (char **e = environ; *e; e++) {
    [env addObject:@(*e)];
  }
  SetVariables(env, vars);
  NSString *openURL = o[@"openURL"];
  [o removeObjectsForKeys:@[ @"sandbox", @"reload", @"set", @"mute", @"mic", @"micLoop", @"camera", @"cameraLoop", @"openURL" ]];
  NSMutableDictionary *req = [@{ @"action": @"run", @"argv": rest, @"env": env, @"cwd": NSFileManager.defaultManager.currentDirectoryPath } mutableCopy];
  [req addEntriesFromDictionary:o];
  req[@"owner"] = SROwnerOf(getppid());

  if (o[@"waitFor"]) {
    req[@"waitFor"] = Target(o[@"waitFor"]);
  }
  if (openURL) {
    req[@"launch"] = Opening(openURL);
  }
  if (capture) {
    req[@"devices"] = devices;
    req[@"set"] = set;
  }
  if (o[@"timeout"]) {
    req[@"timeout"] = @([o[@"timeout"] doubleValue]);
  }
  *request = req;
  return nil;
}

// `run` as if the app ran in this terminal: with our stdio, for as long as we do.
static int RunHere(NSDictionary *req) {
  NSDictionary *err = nil;
  int s = Connect(YES, &err);
  if (s < 0) {
    return FailWith(err, nil);
  }
  int fds[3] = { 0, 1, 2 };
  if (simrund_send(s, (__bridge CFDictionaryRef)req, fds, 3)) {
    return Fail(@"send failed");
  }
  // Ctrl-C / SIGTERM: exiting closes the socket, which makes SimRun terminate the app.
  for (;;) {
    NSDictionary *msg = CFBridgingRelease(simrund_recv(s, NULL, NULL));
    if (!msg) {
      return Fail(@"lost connection to SimRun");
    }
    if ([msg[@"crash"] isKindOfClass:NSString.class]) {
      fprintf(stderr, "\nsimrun: %s", [msg[@"crash"] UTF8String]);
    }
    if ([msg[@"exit"] isKindOfClass:NSNumber.class]) {
      int st = [msg[@"exit"] intValue];
      return WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
    }
    if (msg[@"error"]) {
      return FailWith(msg, nil);
    }
  }
}

static int Launched(NSDictionary *app) {
  if (app[@"error"]) {
    return FailWith(app, nil);
  }
  if (gJSON) {
    PrintJSON(AppJSON(app));
  } else {
    Print([NSString stringWithFormat:@"%@ is running: pid %@, profile %@, usable after %.1f s\nlog: %@", app[@"title"], app[@"pid"],
                                     app[@"profile"] ?: @"default", [app[@"seconds"] doubleValue], app[@"log"]]);
  }
  return kOK;
}
static double Patience(NSDictionary *req) {   // SimRun gives up first, and says why
  return (req[@"timeout"] ? [req[@"timeout"] doubleValue] : 60) + 60;
}

int Run(NSArray<NSString *> *args) {
  NSMutableDictionary *req = nil;
  NSString *err = RunRequest(args, nil, &req);
  if (err) {
    return FailWith(Error(@"usage", @"%@", err), nil);
  }
  return req[@"detach"] ? Launched(Ask(req, YES, Patience(req), nil, nil)) : RunHere(req);
}

int RelaunchApp(NSString *app, NSString *profile) {
  NSMutableDictionary *req = [@{ @"action": @"relaunch", @"instance": app } mutableCopy];
  req[@"profile"] = profile;
  return Launched(Ask(req, NO, Patience(req), nil, nil));
}

int Relaunch(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile", @"--wait-for": @"waitFor", @"--timeout": @"timeout" }, nil, 1, 1, o, rest)) {
    return kUsage;
  }
  NSMutableDictionary *req = [@{ @"action": @"relaunch", @"instance": rest[0] } mutableCopy];
  req[@"profile"] = o[@"profile"];
  req[@"waitFor"] = o[@"waitFor"] ? Target(o[@"waitFor"]) : nil;
  req[@"timeout"] = o[@"timeout"] ? @([o[@"timeout"] doubleValue]) : nil;
  return Launched(Ask(req, NO, Patience(req), nil, nil));
}

// ---------------------------------------------------------------- logs
NSArray<NSString *> *LogTail(NSString *path, NSUInteger lines) {
  NSFileHandle *f = [NSFileHandle fileHandleForReadingAtPath:path];
  unsigned long long size = [f seekToEndOfFile], most = 1 << 20;
  [f seekToFileOffset:size > most ? size - most : 0];
  NSData *d = [f readDataToEndOfFile] ?: [NSData data];
  NSString *text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
  NSMutableArray *all = [[text componentsSeparatedByString:@"\n"] mutableCopy];
  if (![all.lastObject length]) {
    [all removeLastObject];
  }
  return all.count > lines ? [all subarrayWithRange:NSMakeRange(all.count - lines, lines)] : all;
}

int Logs(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile", @"-n": @"lines", @"--lines": @"lines", @"-f": @"follow", @"--follow": @"follow" },
             @[ @"-f", @"--follow" ], 0, 1, o, rest)) {
    return kUsage;
  }
  if (gJSON && o[@"follow"]) {
    return Usage();
  }
  NSDictionary *app = nil;
  NSString *path;
  if (rest.count) {
    NSMutableDictionary *req = [@{ @"action": @"logs", @"instance": rest[0] } mutableCopy];
    req[@"profile"] = o[@"profile"];
    app = Request(req, NO);
    if (app[@"error"]) {
      return FailWith(app, nil);
    }
    path = app[@"log"];
  } else {
    char own[1024];
    simrund_log_path(own, sizeof own);
    path = @(own);
  }
  NSString *lines = o[@"lines"] ?: @"100";
  if (o[@"follow"]) {
    execl("/usr/bin/tail", "tail", "-n", lines.UTF8String, "-F", path.fileSystemRepresentation, (char *)NULL);
    return Fail(@"cannot run tail: %s", strerror(errno));
  }
  NSArray *tail = LogTail(path, (NSUInteger)MAX(lines.integerValue, 0));
  if (gJSON) {
    NSMutableDictionary *out = [@{ @"log": path, @"lines": tail } mutableCopy];
    out[@"app"] = app ? AppJSON(app) : nil;
    out[@"exit"] = app[@"exit"] ? ExitJSON(app[@"exit"]) : nil;
    PrintJSON(out);
    return kOK;
  }
  for (NSString *line in tail) {
    Print(line);
  }
  if (app[@"exit"]) {
    fflush(stdout);
    fprintf(stderr, "simrun: %s (pid %d) %s%s\n", [app[@"title"] UTF8String], [app[@"pid"] intValue], [app[@"exit"][@"reason"] UTF8String],
            CrashText(app[@"exit"]).UTF8String);
  }
  return kOK;
}
