// launch.m — `skyroom run`, `relaunch` and `logs`.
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

// The request `run`'s options and arguments make, or what is wrong with them. `capture`: those of `capture`, whose own options
// stay in the request under their keys; it chooses devices and settings itself.
NSString *RunRequest(NSMutableDictionary *o, NSMutableArray<NSString *> *rest, BOOL capture, NSMutableDictionary **request) {
  if (!rest.firstObject.length) {
    return @"which app? Give an .app";
  }
  const char *record = getenv("NETWORK_RECORD");
  if (capture && (o[@"record"] || (record && *record))) {
    return @"a capture doesn't record: record a run with skyroom run --record <file.har>, then capture with --replay <file.har>";
  }
  BOOL all = rest.count > 1 && [rest[1] isEqualToString:@"--"];
  if (all) {
    [rest removeObjectAtIndex:1];
  }
  NSMutableString *warnings = [NSMutableString string];
  for (NSString *arg in all ? @[] : [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    NSString *flag = [arg componentsSeparatedByString:@"="][0];
    if (!FindOption(gCommand, flag) && ![@[ @"--json", @"--help" ] containsObject:flag]) {
      continue;
    }
    if ([flag hasPrefix:@"--"]) {
      gJSON = gJSON || [rest containsObject:@"--json"];
      return [NSString stringWithFormat:@"%@ is an option of skyroom %@, which goes before the app. To give it to the app: %@ -- %@", flag, gCommand->name, rest[0].lastPathComponent, arg];
    }
    [warnings appendFormat:@"skyroom: %@ comes after the app, so the app gets it. Options of skyroom go before the app\n", arg];
  }
  fputs(warnings.UTF8String, stderr);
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
  rest[0] = AbsolutePath(rest[0]);   // SkyRoom has its own working directory
  if (o[@"insert"]) {
    o[@"insert"] = AbsolutePath(o[@"insert"]);
  }
  for (NSUInteger i = 0; i < [o[@"pick"] count]; i++) {
    o[@"pick"][i] = AbsolutePath(o[@"pick"][i]);
  }
  const char *headless = getenv("SKYROOM_HEADLESS");   // for every run, e.g. in an agent's or CI's environment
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
  if ((problem = DeterminismVariables(o, vars))) {
    return problem;
  }
  vars[@"SANDBOX"] = [o[@"sandbox"] isEqual:@YES] ? @"1" : nil;
  vars[@"RELOAD"] = o[@"reload"] ? @"1" : nil;
  vars[@"SKYROOM_SETTINGS"] = settings;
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
  AskForRuntime(req, o);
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

// `run` as if the app ran in this terminal: with our stdio, for as long as we do. Ctrl-C / SIGTERM: exiting closes the
// socket, which makes SkyRoom terminate the app.
static int RunHere(NSDictionary *req) {
  int fds[3] = { 0, 1, 2 };
  NSDictionary *last = Converse(req, YES, 0, fds, ^BOOL(NSDictionary *message) {
    if (message[@"crash"]) {
      fprintf(stderr, "\nskyroom: %s", [message[@"crash"] UTF8String]);
    } else if (message[@"lacks"]) {
      fprintf(stderr, "skyroom: the app runs without %s\n", [message[@"lacks"] UTF8String]);
    }
    return !message[@"exit"];
  });
  if (last[@"exit"]) {
    int st = [last[@"exit"] intValue];
    return WIFEXITED(st) ? WEXITSTATUS(st) : 128 + WTERMSIG(st);
  }
  return last ? FailWith(last, nil) : Fail(@"lost connection to SkyRoom");
}

static int Launched(NSDictionary *app) {
  if (app[@"error"]) {
    int status = FailWith(app, nil);
    for (NSString *lack in gJSON ? nil : app[@"lacks"]) {
      fprintf(stderr, "It runs without %s\n", lack.UTF8String);
    }
    return status;
  }
  if (gJSON) {
    PrintJSON(AppJSON(app));
  } else {
    Print([NSString stringWithFormat:@"%@ is running: pid %@, profile %@, usable after %.1f s\nlog: %@", app[@"title"], app[@"pid"],
                                     app[@"profile"] ?: @"default", [app[@"seconds"] doubleValue], app[@"log"]]);
    for (NSString *lack in app[@"lacks"]) {
      Print([@"runs without: " stringByAppendingString:lack]);
    }
  }
  return kOK;
}
static double Patience(NSDictionary *req) {   // SkyRoom gives up first, and says why
  return (req[@"timeout"] ? [req[@"timeout"] doubleValue] : 60) + 60;
}

static int Run(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *req = nil;
  NSString *problem = RunRequest(o, rest, NO, &req);
  if (problem) {
    return FailWith(Error(@"usage", @"%@", problem), nil);
  }
  return req[@"detach"] ? Launched(Ask(req, YES, Patience(req), nil)) : RunHere(req);
}
const Command RunCommand = {
  .name = @"run",
  .does = @"run an iOS or macOS app; --detach leaves it running, --headless without a window",
  .synopsis = @"[options] <App.app | sim-binary> [[--] args...]",
  .help = @"Run an app in SkyRoom (started in the background if it isn't open). Its output goes to this terminal, Ctrl-C quits it, and skyroom exits with its status. Arguments after the app are the app's; long options of skyroom are refused there, unless -- comes right after the app. A macOS app runs too, always hidden and silent, with data and pasteboards of its own; so far build, reload, relaunch, quit, list, logs, crash, profiles, set, pick, screenshot, inspect, capture, eval and test work with it, and of the options here -p, --insert, --headless, --pick, --mute, --reload, --set, --time-zone, --detach, --wait-for, --while and --timeout.",
  .options = OPTIONS({ @"-p, --profile", @"<name>", @"profile", @"run it with the data of this profile (files, app groups, keychain), created on first use (default: its default container), e.g. to run it twice with separate data" },
                     { @"-r, --runtime", @"<spec>", @"runtime", @"on this iOS runtime: a build, version or RuntimeRoot (default: SkyRoom's)" },
                     { @"-d, --device", @"<name>", @"device", @"as this device type: a name or identifier (default: the runtime's)", kRepeated },
                     { @"--insert", @"<dylib>", @"insert", @"inject this dylib too" },
                     { @"--headless", nil, @"headless", @"with no window, never bringing SkyRoom forward (SKYROOM_HEADLESS=1: always), for running apps in the background and side by side; drive them with eval, screenshot and inspect. They get a pasteboard of their own, and skyroom pick answers their file pickers" },
                     { @"--pick", @"<path>", @"pick", @"answer its file pickers with this file or folder's files (repeatable): an open picker gets the first that fits (all, if it takes several), a save picker writes into the folder. No panel comes up", kRepeated },
                     { @"--sandbox", nil, @"sandbox", @"keep the app out of the Mac's files: it can use its own data and what apps share, the files you name or pick, and nothing else of yours (SANDBOX=1 does the same)" },
                     { @"--mute", nil, @"mute", @"silence the app: everything it plays, web views' media and its system sounds (AUDIO_MUTE=1 does the same)" },
                     { @"--mic", @"<source>", @"mic", @"what the app records: mac (the Mac's microphone, the default), system (what the Mac plays, but the app itself) or an audio file, played from its start each time the app starts recording, then silence (AUDIO_INPUT=<source>)" },
                     { @"--mic-loop", nil, @"micLoop", @"play the --mic file over and over (AUDIO_INPUT_LOOP=1)" },
                     { @"--camera", @"<source>", @"camera", @"what the app's camera sees: mac (the Mac's camera, the default; or mac:<device>) or an image or video file (CAMERA_INPUT=<source>)" },
                     { @"--camera-loop", nil, @"cameraLoop", @"play the --camera video file over and over (CAMERA_INPUT_LOOP=1)" },
                     { @"--reload", nil, @"reload", @"let skyroom reload also replace views' bodies with views of other types (RELOAD=1)" },
                     { @"--set", @"<key>=<value>", @"set", @"start it with this setting (repeatable), as skyroom set changes it later", kRepeated },
                     { @"--clock", @"<speed>", @"clock", @"the app's time: manual, which passes only while a script waits, jump, which skips what a script and the app only wait for, or how many times faster than real time it passes: 10, or 0.1 for ten times slower" },
                     { @"--date", @"<date>", @"date", @"the date the app starts at: 2026-01-31, 2026-01-31T09:30 (in its time zone) or 2026-01-31T09:30:00Z" },
                     { @"--time-zone", @"<name>", @"timeZone", @"the app's time zone, e.g. Europe/Prague" },
                     { @"--seed", @"<number>", @"seed", @"random numbers and UUIDs that are the same in every run" },
                     { @"--record", @"<file.har>", @"record", @"record the app's HTTP requests and their responses; it may hold secrets" },
                     { @"--replay", @"<file.har>", @"replay", @"answer its HTTP requests from a recording, offline; with --record of the same file too, the ones it lacks come from the network and are added" },
                     { @"--network", @"<condition>", @"network", @"offline, slow or latency=<ms>,rate=<kB/s>" },
                     { @"--detach", nil, @"detach", @"return as soon as the app is usable (it has drawn its first frame and takes scripts) and leave it running, its output in a log (skyroom logs). If it can't start or crashes, say why, with the end of its log" },
                     { @"--wait-for", @"<element>", @"waitFor", @"with --detach: return only once this is on screen: a text, or a locator such as 'getByRole(\"button\", { name: \"Save\" })'" },
                     { @"--while", @"<pid>", @"while", @"with --detach: quit it when this process ends. In a script: --while $$" },
                     { @"--open-url", @"<url>", @"openURL", @"launch it with this URL, as openurl opens one" },
                     { @"--timeout", @"<s>", @"timeout", @"with --detach: how long to wait for all that (default 60)", kNumber }),
  .most = kAny,
  .stopsAtFirst = YES,
  .run = Run,
};

int RelaunchApp(NSString *app, NSString *profile) {
  NSMutableDictionary *req = [@{ @"action": @"relaunch", @"instance": app } mutableCopy];
  req[@"profile"] = profile;
  return Launched(Ask(req, NO, Patience(req), nil));
}

static int Relaunch(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *req = [@{ @"action": @"relaunch", @"instance": rest[0] } mutableCopy];
  req[@"profile"] = o[@"profile"];
  req[@"waitFor"] = o[@"waitFor"] ? Target(o[@"waitFor"]) : nil;
  req[@"timeout"] = o[@"timeout"] ? @([o[@"timeout"] doubleValue]) : nil;
  return Launched(Ask(req, NO, Patience(req), nil));
}
const Command RelaunchCommand = {
  .name = @"relaunch",
  .does = @"quit an app and run it again as it was",
  .synopsis = @"[options] <pid | app>",
  .help = @"Quit an app (if it still runs) and run it again as it was, detached: after a rebuild.",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"--wait-for", @"<element>", @"waitFor", @"return only once this is on screen, as in skyroom run" },
                     { @"--timeout", @"<s>", @"timeout", @"how long to wait for all that (default 60)", kNumber }),
  .least = 1,
  .most = 1,
  .run = Relaunch,
};

// ---------------------------------------------------------------- logs
NSArray<NSString *> *LogTail(NSString *path, NSUInteger lines, NSUInteger *before) {
  NSData *log = [NSData dataWithContentsOfFile:path] ?: NSData.data;
  const char *start = log.bytes, *from = start + log.length;
  for (NSUInteger i = 0; i < lines && from > start; i++) {
    from--;
    while (from > start && from[-1] != '\n') {
      from--;
    }
  }
  if (before) {
    *before = 0;
    for (const char *p = start; p < from; p++) {
      *before += *p == '\n';
    }
  }
  NSData *d = [log subdataWithRange:NSMakeRange((NSUInteger)(from - start), log.length - (NSUInteger)(from - start))];
  NSString *text = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
  NSMutableArray *all = [[text componentsSeparatedByString:@"\n"] mutableCopy];
  if (![all.lastObject length]) {
    [all removeLastObject];
  }
  return all;
}

static int Logs(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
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
    skyroomd_log_path(own, sizeof own);
    path = @(own);
  }
  NSString *lines = o[@"lines"] ?: @"100";
  if (o[@"follow"]) {
    execl("/usr/bin/tail", "tail", "-n", lines.UTF8String, "-F", path.fileSystemRepresentation, (char *)NULL);
    return Fail(@"cannot run tail: %s", strerror(errno));
  }
  NSUInteger before;
  NSArray *tail = LogTail(path, (NSUInteger)MAX(lines.integerValue, 0), &before);
  if (gJSON) {
    NSMutableDictionary *out = [@{ @"log": path, @"lines": tail } mutableCopy];
    out[@"before"] = before ? @(before) : nil;
    out[@"app"] = app ? AppJSON(app) : nil;
    out[@"exit"] = app[@"exit"] ? ExitJSON(app[@"exit"]) : nil;
    PrintJSON(out);
    return kOK;
  }
  if (before) {
    fprintf(stderr, "skyroom: earlier lines left out: %lu, -n %lu shows all\n", before, before + tail.count);
  }
  for (NSString *line in tail) {
    Print(line);
  }
  if (app[@"exit"]) {
    fflush(stdout);
    fprintf(stderr, "skyroom: %s (pid %d) %s%s\n", [app[@"title"] UTF8String], [app[@"pid"] intValue], [app[@"exit"][@"reason"] UTF8String],
            CrashText(app[@"exit"]).UTF8String);
  }
  return kOK;
}
const Command LogsCommand = {
  .name = @"logs",
  .does = @"what an app has written, and why it exited",
  .synopsis = @"[options] [<pid | app>]",
  .help = @"The end of the log of a detached app, also after it has exited, and then why it did; without an app, of SkyRoom's own log.",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"-n, --lines", @"<lines>", @"lines", @"(default 100)", kNumber },
                     { @"-f, --follow", nil, @"follow", @"follow it until Ctrl-C" }),
  .most = 1,
  .run = Logs,
};

static int Log(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Logs([@{ @"lines": @"50", @"follow": @YES } mutableCopy], rest);
}
const Command LogCommand = {
  .name = @"log",
  .help = @"Follow SkyRoom's own log, as logs -n 50 -f does.",
  .run = Log,
};
