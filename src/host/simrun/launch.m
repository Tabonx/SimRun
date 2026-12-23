// launch.m — `simrun run`, `relaunch` and `logs`.
#import "client.h"
#import "running/running.h"
#include <sys/wait.h>

extern char **environ;

// The request `run`'s arguments make, or what is wrong with them.
NSString *RunRequest(NSArray<NSString *> *args, NSMutableDictionary **request) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  NSString *err = ParseOptions(args, @{ @"-p": @"profile", @"--profile": @"profile", @"-r": @"runtime", @"--runtime": @"runtime",
                                        @"-d": @"device", @"--device": @"device", @"--insert": @"insert",
                                        @"--headless": @"headless", @"--sandbox": @"sandbox", @"--mute": @"mute", @"--pick": @"pick",
                                        @"--mic": @"mic", @"--mic-loop": @"micLoop",
                                        @"--camera": @"camera", @"--camera-loop": @"cameraLoop",
                                        @"--with-watch-app": @"withWatchApp", @"--reload": @"reload", @"--set": @"set", @"--detach": @"detach",
                                        @"--wait-for": @"waitFor", @"--timeout": @"timeout" },
                               [NSSet setWithObjects:@"--headless", @"--sandbox", @"--mute", @"--reload", @"--mic-loop", @"--camera-loop", @"--with-watch-app", @"--detach", nil],
                               [NSSet setWithObjects:@"--pick", @"--set", nil],
                               YES, o, rest);
  if (err || !rest.count) {
    return err ?: @"which app? Give an .app";
  }
  if (!o[@"detach"] && (o[@"waitFor"] || o[@"timeout"] || gJSON)) {
    return @"--wait-for, --timeout and --json go with --detach: otherwise the output is the app's";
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
  NSMutableArray *env = [NSMutableArray array];
  BOOL mute = [o[@"mute"] isEqual:@YES];
  // the app's own variables (app.dylib's audio and camera modules), replacing the terminal's
  for (char **e = environ; *e; e++) {
    if (!(mute && !strncmp(*e, "AUDIO_MUTE=", 11)) && !(mic && !strncmp(*e, "AUDIO_INPUT=", 12)) &&
        !(micLoop && !strncmp(*e, "AUDIO_INPUT_LOOP=", 17)) && !(cam && !strncmp(*e, "CAMERA_INPUT=", 13)) &&
        !(camLoop && !strncmp(*e, "CAMERA_INPUT_LOOP=", 18))) {
      [env addObject:@(*e)];
    }
  }
  if ([o[@"sandbox"] isEqual:@YES]) {
    [env addObject:@"SANDBOX=1"];
  }
  if (settings) {
    [env addObject:settings];
  }
  if (o[@"reload"]) {
    [env addObject:@"RELOAD=1"];
  }
  if (mute) {
    [env addObject:@"AUDIO_MUTE=1"];
  }
  if (mic) {
    [env addObject:[@"AUDIO_INPUT=" stringByAppendingString:mic]];
  }
  if (micLoop) {
    [env addObject:@"AUDIO_INPUT_LOOP=1"];
  }
  if (cam) {
    [env addObject:[@"CAMERA_INPUT=" stringByAppendingString:cam]];
  }
  if (camLoop) {
    [env addObject:@"CAMERA_INPUT_LOOP=1"];
  }
  [o removeObjectsForKeys:@[ @"sandbox", @"reload", @"set", @"mute", @"mic", @"micLoop", @"camera", @"cameraLoop" ]];
  NSMutableDictionary *req = [@{ @"action": @"run", @"argv": rest, @"env": env, @"cwd": NSFileManager.defaultManager.currentDirectoryPath } mutableCopy];
  [req addEntriesFromDictionary:o];
  req[@"owner"] = SROwnerOf(getppid());

  if (o[@"waitFor"]) {
    req[@"waitFor"] = Target(o[@"waitFor"]);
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
  NSString *err = RunRequest(args, &req);
  if (err) {
    return FailWith(Error(@"usage", @"%@", err), nil);
  }
  return req[@"detach"] ? Launched(Ask(req, YES, Patience(req), nil, nil)) : RunHere(req);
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
