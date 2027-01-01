// apps.m — the running apps and SkyRoom itself: `skyroom list`, `quit`, `show`, `hub`, `status` and `stop`.
#import "client.h"
#import "running/running.h"

static NSString *Since(NSDate *date) {
  return date ? SRDescribeDuration(-date.timeIntervalSinceNow) : @"-";
}
// `list --all`: the apps of every SkyRoom on this Mac, and the booted simulators.
static int ListAll(void) {
  NSMutableArray *servers = [NSMutableArray array], *simulators = [NSMutableArray array];
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"PID", @"APP", @"DEVICE", @"RUNTIME", @"RUNS", @"UNUSED", @"MEMORY", @"OWNER", @"FOLDER" ]];
  for (NSDictionary *s in SRRunningServers()) {
    NSMutableArray *apps = [NSMutableArray array];
    [rows addObject:@[ [s[@"pid"] description], s[@"error"] ? @"SkyRoom (doesn't answer)" : @"SkyRoom", @"-", @"-", @"-", @"-",
                       SRDescribeMemory([s[@"memory"] unsignedLongLongValue]), @"-", SRDescribeFolder(s[@"place"]) ]];
    for (NSDictionary *i in s[@"apps"]) {
      [apps addObject:AppJSON(i)];
      [rows addObject:@[ [i[@"pid"] description], [NSString stringWithFormat:@"  %@%@", i[@"title"], i[@"headless"] ? @" (headless)" : @""],
                         i[@"device"] ?: @"-", i[@"runtime"], Since(i[@"started"]), Since(i[@"lastUsed"]),
                         SRDescribeMemory([i[@"memory"] unsignedLongLongValue]), i[@"owner"] ?: @"-", i[@"cwd"] ? SRDescribeFolder(i[@"cwd"]) : @"-" ]];
    }
    NSMutableDictionary *server = [@{ @"pid": s[@"pid"], @"socket": s[@"socket"], @"folder": s[@"place"], @"memory": s[@"memory"], @"apps": apps } mutableCopy];
    server[@"error"] = s[@"error"];
    [servers addObject:server];
  }
  if (rows.count > 1 && !gJSON) {
    PrintTable(rows);
  }
  rows = [NSMutableArray arrayWithObject:@[ @"SIMULATOR", @"NAME", @"RUNTIME", @"APPS", @"RUNS", @"MEMORY", @"OWNER", @"FOLDER" ]];
  SRLook *look = [SRLook now];
  for (NSDictionary *found in look.simulators) {
    NSMutableDictionary *s = [found mutableCopy];
    [s addEntriesFromDictionary:[look detailsOfSimulator:found]];
    NSMutableDictionary *simulator = [@{ @"udid": s[@"udid"], @"name": s[@"name"], @"runtime": s[@"runtime"], @"apps": s[@"apps"], @"memory": s[@"memory"],
                                         @"deviceSet": s[@"set"], @"runningSeconds": @(lround(-[s[@"started"] timeIntervalSinceNow])) } mutableCopy];
    simulator[@"owner"] = s[@"owner"];
    simulator[@"folder"] = s[@"cwd"];
    [simulators addObject:simulator];
    [rows addObject:@[ s[@"udid"], s[@"name"], s[@"runtime"], [s[@"apps"] count] ? [s[@"apps"] componentsJoinedByString:@", "] : @"-", Since(s[@"started"]),
                       SRDescribeMemory([s[@"memory"] unsignedLongLongValue]), s[@"owner"] ?: @"-", s[@"cwd"] ? SRDescribeFolder(s[@"cwd"]) : @"-" ]];
  }
  if (gJSON) {
    PrintJSON(@{ @"servers": servers, @"simulators": simulators });
  } else if (rows.count > 1) {
    PrintTable(rows);
  }
  return kOK;
}

static int List(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  if (o[@"all"]) {
    return ListAll();
  }
  NSDictionary *reply = Request(@{ @"action": @"list" }, NO);
  if (reply[@"error"] && ![reply[@"code"] isEqual:@"not_running"]) {   // not running: no apps
    return FailWith(reply, nil);
  }
  NSMutableArray *apps = [NSMutableArray array];
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"PID", @"APP", @"PROFILE", @"DEVICE", @"RUNTIME" ]];
  for (NSDictionary *i in reply[@"instances"]) {
    NSDictionary *a = AppJSON(i);
    [apps addObject:a];
    NSString *title = [NSString stringWithFormat:@"%@%@%@", a[@"name"], [a[@"headless"] boolValue] ? @" (headless)" : @"",
                                                 [a[@"suspended"] boolValue] ? @" (suspended)" : [a[@"ready"] boolValue] ? @"" : @" (launching)"];
    [rows addObject:@[ [a[@"pid"] description], title, a[@"profile"], a[@"device"] ?: @"-", a[@"runtime"] ?: @"-" ]];
  }
  if (gJSON) {
    PrintJSON(@{ @"apps": apps });
  } else if (apps.count) {
    PrintTable(rows);
  }
  return kOK;
}

const Command ListCommand = {
  .name = @"list",
  .does = @"the running apps",
  .synopsis = @"[--all]",
  .help = @"The running apps.",
  .options = OPTIONS({ @"--all", nil, @"all", @"those of every SkyRoom on this Mac, and the booted simulators, with who started them, from where, how long they run and their memory" }),
  .run = List,
};

static int Tell(NSString *action, NSString *app, NSDictionary *options, NSString *done) {
  NSDictionary *reply = Request(About(action, app, options), NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  NSString *warning = reply[@"warning"];
  if (gJSON) {
    PrintJSON(warning ? @{ done: @YES, @"warning": warning } : @{ done: @YES });
  } else if (warning) {
    fprintf(stderr, "warning: %s\n", warning.UTF8String);
  }
  return kOK;
}

static int Quit(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Tell(@"quit", rest[0], o, @"quit");
}
const Command QuitCommand = {
  .name = @"quit",
  .does = @"quit an app",
  .synopsis = @"[options] <pid | app>",
  .help = @"Quit a running app (app: its name, bundle ID, executable or path).",
  .options = OPTIONS(PROFILE_OPTION),
  .least = 1,
  .most = 1,
  .run = Quit,
};

static int Show(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Tell(@"front", rest[0], o, @"shown");
}
const Command ShowCommand = {
  .name = @"show",
  .does = @"open an app's window",
  .synopsis = @"[options] <pid | app>",
  .help = @"Open a running app's window: in front, or behind the others if an agent asks.",
  .options = OPTIONS(PROFILE_OPTION),
  .least = 1,
  .most = 1,
  .run = Show,
};

static int Hub(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *error = OpenInterface(SRIsPerson(SROwnerOf(getppid())));
  if (error) {
    return FailWith(error, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"shown": @YES });
  }
  return kOK;
}
const Command HubCommand = {
  .name = @"hub",
  .does = @"open a window with all apps and simulators",
  .help = @"Open a window with what skyroom list --all prints, live.",
  .run = Hub,
};

static int Status(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *reply = Request(@{ @"action": @"status" }, NO);
  BOOL off = [reply[@"code"] isEqual:@"not_running"];
  if (reply[@"error"] && !off) {
    return FailWith(reply, nil);
  }
  long n = [reply[@"instances"] longValue];
  if (gJSON) {
    PrintJSON(off ? @{ @"running": @NO, @"app": SROwnApp() ?: @"" } : @{ @"running": @YES, @"app": SROwnApp() ?: @"", @"pid": reply[@"pid"], @"runtime": reply[@"runtime"], @"appCount": @(n), @"misfits": reply[@"misfits"] ?: @{} });
  } else {
    Print(off ? @"not running" : [NSString stringWithFormat:@"running (pid %@), %@, %ld app%s", reply[@"pid"], reply[@"runtime"], n, n == 1 ? "" : "s"]);
    Print(SROwnApp() ?: @"SkyRoom.app not found");
    for (NSString *system in [reply[@"misfits"] allKeys]) {
      Print([NSString stringWithFormat:@"what SkyRoom can't fit into %@:\n  %@", system, [reply[@"misfits"][system] componentsJoinedByString:@"\n  "]]);
    }
  }
  return off ? kNotRunning : kOK;
}
const Command StatusCommand = {
  .name = @"status",
  .does = @"whether SkyRoom is running",
  .help = @"Whether SkyRoom is running, and which methods of iOS and macOS it couldn't replace since it started, for an update has changed them.",
  .run = Status,
};

static int Stop(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *reply = Request(@{ @"action": @"stop" }, NO);
  BOOL off = [reply[@"code"] isEqual:@"not_running"];
  if (reply[@"error"] && !off) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"stopped": @(!off) });
  } else {
    Print(off ? @"not running" : @"stopped");
  }
  return kOK;
}
const Command StopCommand = {
  .name = @"stop",
  .does = @"quit SkyRoom and every app in it",
  .help = @"Quit SkyRoom and every app in it.",
  .run = Stop,
};
