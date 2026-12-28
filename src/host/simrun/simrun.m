// simrun — SimRun's command line: run iOS-Simulator apps in SimRun and manage them. A client of SimRun.app over its Unix
// socket (simrund_proto.h); `run` starts SimRun, headless, when it isn't running. `simrun help` lists the commands.
//
// The commands with more to them have files of their own: launch.m, determinism.m, eval.m, state.m, mcp.m, skill.m.
//
// `simrun run` behaves like running the app directly: its stdout/stderr go to this terminal, the exit status is the
// app's, and Ctrl-C (or killing simrun) terminates the app.
#import <Foundation/Foundation.h>
#import "client.h"
#import "build/build.h"
#import "running/running.h"

static const char kUsageText[] =
  "  run [options] <App.app | sim-binary> [args...]\n"
  "        Run an app in SimRun (started in the background if it isn't open). Its output goes to this terminal,\n"
  "        Ctrl-C quits it, and simrun exits with its status. Arguments after the app are the app's.\n"
  "        -p, --profile <name>   run it with the data of this profile (files, app groups, keychain), created on first use\n"
  "                               (default: its default container), e.g. to run it twice with separate data\n"
  "        -r, --runtime <spec>   on this runtime of the app's platform: a build, version or RuntimeRoot\n"
  "                               (default: SimRun's iOS runtime, or the newest watchOS one)\n"
  "        -d, --device <name>    as this device type: a name or identifier (default: the runtime's)\n"
  "        --insert <dylib>       inject this sim dylib too\n"
  "        --with-watch-app       also run the Watch app an iPhone app contains (its Watch/ folder) on the paired\n"
  "                               Apple Watch\n"
  "        --headless             with no window, never bringing SimRun forward (SIMRUN_HEADLESS=1: always), for\n"
  "                               running apps in the background and side by side; drive them with eval,\n"
  "                               screenshot and inspect. They get a pasteboard of their own, and simrun pick\n"
  "                               answers their file pickers\n"
  "        --pick <path>          answer its file pickers with this file or folder's files (repeatable): an open\n"
  "                               picker gets the first that fits (all, if it takes several), a save picker\n"
  "                               writes into the folder. No panel comes up\n"
  "        --sandbox              keep the app out of the Mac's files: it can use its own data and what apps share,\n"
  "                               the files you name or pick, and nothing else of yours (SANDBOX=1 does the same)\n"
  "        --mute                 silence the app: everything it plays, web views' media and its system sounds\n"
  "                               (AUDIO_MUTE=1 does the same)\n"
  "        --mic <source>         what the app records: mac (the Mac's microphone, the default), system (what\n"
  "                               the Mac plays, but the app itself) or an audio file, played from its start\n"
  "                               each time the app starts recording, then silence (AUDIO_INPUT=<source>)\n"
  "        --mic-loop             play the --mic file over and over (AUDIO_INPUT_LOOP=1)\n"
  "        --camera <source>      what the app's camera sees: mac (the Mac's camera, the default; or mac:<device>)\n"
  "                               or an image or video file (CAMERA_INPUT=<source>)\n"
  "        --camera-loop          play the --camera video file over and over (CAMERA_INPUT_LOOP=1)\n"
  "        --reload               let simrun reload also replace views' bodies with views of other types (RELOAD=1)\n"
  "        --set <key>=<value>    start it with this setting (repeatable), as simrun set changes it later\n"
  "        --clock <speed>        the app's time: manual, which passes only while a script waits, jump, which skips\n"
  "                               what a script and the app only wait for, or how many times faster than real\n"
  "                               time it passes: 10, or 0.1 for ten times slower\n"
  "        --date <date>          the date the app starts at: 2026-01-31, 2026-01-31T09:30 (in its time zone) or\n"
  "                               2026-01-31T09:30:00Z\n"
  "        --time-zone <name>     the app's time zone, e.g. Europe/Prague\n"
  "        --seed <number>        random numbers and UUIDs that are the same in every run\n"
  "        --record <file.har>    record the app's HTTP requests and their responses; it may hold secrets\n"
  "        --replay <file.har>    answer its HTTP requests from a recording, offline; with --record of the\n"
  "                               same file too, the ones it lacks come from the network and are added\n"
  "        --network <condition>  offline, slow or latency=<ms>,rate=<kB/s>\n"
  "        --detach               return as soon as the app is usable (it has drawn its first frame and takes\n"
  "                               scripts) and leave it running, its output in a log (simrun logs). If it can't\n"
  "                               start or crashes, say why, with the end of its log\n"
  "        --wait-for <element>   with --detach: return only once this is on screen: a text, or a locator such\n"
  "                               as 'getByRole(\"button\", { name: \"Save\" })'\n"
  "        --while <pid>          with --detach: quit it when this process ends. In a script: --while $$\n"
  "        --open-url <url>       launch it with this URL, as openurl opens one\n"
  "        --timeout <s>          with --detach: how long to wait for all that (default 60)\n"
  "  relaunch <pid | app> [-p <profile>] [--wait-for <element>] [--timeout <s>]\n"
  "                             quit an app (if it still runs) and run it again as it was, detached: after a rebuild\n"
  "  logs [<pid | app>] [-p <profile>] [-n <lines>] [-f]\n"
  "                             the end (100 lines) of the log of a detached app, also after it has exited, and then\n"
  "                             why it did; without an app, of SimRun's own log. -f: follow it until Ctrl-C\n"
  "  list [--all]               the running apps; --all: those of every SimRun on this Mac, and the booted simulators,\n"
  "                             with who started them, from where, how long they run and their memory\n"
  "  hub                        open a window with all of that, live\n"
  "  show <pid | app> [-p <profile>]\n"
  "                             open a running app's window: in front, or behind the others if an agent asks\n"
  "  test [options] <App.app | Tests.xctest | file.xctestrun> [-- args...]\n"
  "                             run a project's XCTest and Swift Testing tests; exits 1 if any fails. simrun test\n"
  "                             --help lists the options\n"
  "  quit <pid | app> [-p <profile>]\n"
  "                             quit a running app (app: its name, bundle ID, executable or path)\n"
  "  screenshot <pid | app> [-p <profile>] [--scale <pixels per point>] [-o <file.png>] [--now]\n"
  "                             save a running app's screen (default: ./<app>.png) once nothing moves on it, after 2 s\n"
  "                             at the latest (longer while animations are slowed); --now: as it is. At --scale 1 it\n"
  "                             costs an agent least, and a pixel is where app.tap(x, y) points\n"
  "  diff [--exact] [--ignore <x,y,width,height>]... [-o <file.png>] <a.png> <b.png>\n"
  "                             whether two screenshots show the same, and where (in points) not; exits 1 if they\n"
  "                             don't. Leaves out the status bar, the home indicator, a caret and faint noise;\n"
  "                             --exact: only what --ignore says. -o: the second one with the changes in red\n"
  "  capture -o <folder> [-f <states.js>] [-d <device>]... [--set <key>=<value>,<value>...]... [--against <folder>]\n"
  "          [--only <state>]... [-j <n>] [run options] <App.app> [args...]\n"
  "                             a picture of each state on each device with each combination of settings, every one of\n"
  "                             a run of its own, headless and with no data (-p: with a copy of this profile's), n\n"
  "                             (8 at most) at once. Into the folder go <state>.png, its text <state>.txt and sheet.png (or\n"
  "                             sheet-1.png and so on) with them all. Open simrun-capture.html to browse them.\n"
  "                             Without -f there is one state, the first screen. The file has them as an object:\n"
  "                               ({ home: {},\n"
  "                                  about: { openURL: 'app://about', waitFor: 'Version' },\n"
  "                                  menu: { args: ['-demo'], run: async () => { await app.getByText('More').tap() } } })\n"
  "                             --only: just these ('menu-*'); --against: what differs from an earlier capture, in\n"
  "                             text and picture, with <state>-diff.png. Exits 1 if a state failed or differs\n"
  "  set <pid | app> [-p <profile>] [<key>=<value>...]\n"
  "                             switch what the Simulator's menus and simctl ui do while the app runs, e.g.\n"
  "                             appearance=dark text-size=accessibility3 orientation=landscape-left time=9:41\n"
  "                             animations=0.1 (ten times slower, or instant);\n"
  "                             =default undoes one, a wrong key prints them all. Without pairs: what is set\n"
  "  eval <pid | app> [-p <profile>] [--snapshot] [--video <file.mp4>] [--sheet <file.png>] [--timeout <s>]\n"
  "       [<script> | - | -f <file>]\n"
  "                             run JavaScript in a running app: prints its console output, then its value; exits\n"
  "                             1 if it throws. The script is the argument, the file, or stdin (-).\n"
  "                             --snapshot: then print the screen as text (app.snapshot()) once the UI has settled;\n"
  "                             it needs no script.\n"
  "                             --video: film the app meanwhile, from the first change on screen to the last; --sheet:\n"
  "                             up to 24 frames of that in one image, each with its time\n"
  "                             It is ended after --timeout (default 60 s, 0: never), or when simrun is\n"
  "  reload <pid | app> [-p <profile>] [--watch] [--command <swiftc command>] [<file.swift>...]\n"
  "                             compile the Swift files that changed since the app was built (or these) the way its\n"
  "                             last Xcode build did, and put them into the running app, which keeps its state and\n"
  "                             draws again. An app from `simrun build` is built and started again when a change can't\n"
  "                             be reloaded. --watch: again on every change; --command: how an app that Xcode didn't\n"
  "                             build is compiled\n"
  "  build [<xcodebuild arguments>]\n"
  "                             build as xcodebuild does with these arguments (build or build-for-testing), but only\n"
  "                             once with xcodebuild itself: after that Xcode's build service is asked directly, which\n"
  "                             takes a fraction of the time. Prints errors and warnings only. Without arguments: what\n"
  "                             was last built in this directory\n"
  "  openurl <pid | app> [-p <profile>] <url>\n"
  "                             open a URL in an app: a scheme it declares, or a universal link of an associated\n"
  "                             domain. An app that has exited is launched for it, as it was run before\n"
  "  background | foreground | lock | unlock <pid | app> [-p <profile>]\n"
  "                             move an app to the background, where iOS suspends it once it has nothing left to\n"
  "                             do, or back; lock: also as if the device were locked (protected data)\n"
  "  memory-warning <pid | app> [-p <profile>]\n"
  "                             have it get a memory warning\n"
  "  push <pid | app> [-p <profile>] [--tap [--action <id>] [--text <reply>]] <payload.json | ->\n"
  "                             push a notification to an app, the payload an { \"aps\": … } as a server sends it;\n"
  "                             --tap: and tap it, which launches an app that has exited\n"
  "  notifications <pid | app> [-p <profile>] [tap [<id>] [--action <id>] [--text <reply>] | deliver <id> | clear]\n"
  "                             the notifications an app has scheduled and got; or tap one (default: the latest),\n"
  "                             choose an action of it, have a scheduled one arrive now, or forget them all\n"
  "  privacy <pid | app> [-p <profile>] [grant | revoke | reset <service | all>]\n"
  "                             an app's permissions, or change one: notifications, camera, microphone, location,\n"
  "                             location-always, contacts, photos, photos-add. An app that asks is allowed, unless revoked\n"
  "  location <pid | app> [-p <profile>] set <lat,lon> | start [--speed <m/s>] <lat,lon> <lat,lon>... | clear\n"
  "                             where the device is, for every app that runs: at a place, or moving along a route\n"
  "                             (at 20 m/s), as an app that may know it is told\n"
  "  widgets <pid | app> [-p <profile>] [--kind <kind>] [-o <directory> [--family <family>] [--limit <n>] [--dark]]\n"
  "                             the widgets of an app; -o: draw their timelines, each entry (or the first <n>) into\n"
  "                             a PNG. Families: small, medium, large, circular, rectangular, inline\n"
  "  intents <pid | app> [-p <profile>]\n"
  "                             the App Intents of an app, with their parameters\n"
  "  intent <pid | app> [-p <profile>] <name> [<parameter>=<value>...] [--options <parameter>[=<text>]]\n"
  "                             perform one as Shortcuts would, and print what it returns and says. A date is ISO 8601,\n"
  "                             an entity its id or a text that finds only it, a list JSON.\n"
  "                             --options: only list what the parameter's picker shows, or finds for a text\n"
  "  background-tasks <pid | app> [-p <profile>] [run <id> [--expire-after <s>]]\n"
  "                             the requests an app has submitted to BGTaskScheduler, or run one now and wait for it to\n"
  "                             end. It expires after 30 s\n"
  "  store <pid | app> [-p <profile>] [use <file.storekit> | off | clear | ask-to-buy <on | off> | fail <on | cancel | off>]\n"
  "  store <pid | app> [-p <profile>] buy | expire | renew | refund | approve | decline <product | transaction>\n"
  "                             test purchases: use has the app sell what a StoreKit file of Xcode says, until off;\n"
  "                             the others do what a customer or the App Store would. Alone: products and transactions.\n"
  "                             Each profile has its own; the app needn't run\n"
  "  icloud <pid | app> [-p <profile>] [sign-in <account> | sign-out]\n"
  "                             profiles signed in to one account, any name, share NSUbiquitousKeyValueStore as devices\n"
  "                             of one iCloud account do. Each starts signed out; the app needn't run\n"
  "  addmedia <pid | app> [-p <profile>] <file>...\n"
  "                             put images, videos and contacts (.vcf) in the photo library and the contacts, which all\n"
  "                             apps share\n"
  "  mcp                        serve these commands as tools to a coding agent: a Model Context Protocol server on\n"
  "                             stdin and stdout\n"
  "  pick <pid | app> [-p <profile>] [--timeout <s>] [--cancel | <path>...]\n"
  "                             answer the app's file picker as if these were chosen (a save picker: the file to\n"
  "                             write, or a folder to write into), or cancel it: the picker open now, else the\n"
  "                             next one within --timeout (default 10 s). Without paths: what the open one asks for\n"
  "  inspect <pid | app> [-p <profile>] [--watch] [--at <x>,<y>] [--png <file> [--3d]] [--check]\n"
  "          [--set <id> <key>=<json>]\n"
  "                             print the app's layer tree as SimRun copies it (View > Show Layers shows it);\n"
  "                             --watch: then a line per update until Ctrl-C; --at: the layers at this point, front to\n"
  "                             back, clear ones last, and the elements there, covered ones too; --png: save the\n"
  "                             copy as drawn on the Mac (--3d: spread out in depth, as its 3D view); --check: compare\n"
  "                             the live copy with a fresh one (exits 1 if they differ); --set: change a layer (hidden,\n"
  "                             opacity, masksToBounds, backgroundColor, borderWidth, borderColor, cornerRadius,\n"
  "                             position, size), e.g. --set 21 'backgroundColor=[1,0,0,1]'\n"
  "  webinspector <pid | app> [-p <profile>]\n"
  "                             let WebKit's inspectors at the app's web views (those it makes inspectable): prints\n"
  "                             the socket, as ios_webkit_debug_proxy -s unix:<socket> takes it\n"
  "  profiles [<app>]\n"
  "                             apps' data containers: their default one and their profiles\n"
  "  profiles delete <app> <profile>...\n"
  "                             delete these, with all the app's data in them; 'test-*' names several. A profile that\n"
  "                             only headless runs have used goes by itself after a week\n"
  "  state save <app> <name> [-p <profile>]\n"
  "                             keep the app's data as it is now under this name: files, preferences, keychain, app\n"
  "                             groups. It takes no time and no space\n"
  "  state restore <app> <name> [-p <profile>] [--relaunch]\n"
  "                             make the app's data exactly that again, quitting the app if it runs. --relaunch:\n"
  "                             then run it again as it was\n"
  "  state import <app> <name> <simulator>\n"
  "                             keep the data the app has in a booted simulator (its UDID, or booted) as a state here,\n"
  "                             without its keychain items\n"
  "  state list [<app>] | delete <app> <name>\n"
  "                             the saved states; or delete one\n"
  "  runtimes                   the installed iOS and watchOS runtimes (* = what apps run on by default)\n"
  "  devices [-r <runtime>]     a runtime's device types (* = the default)\n"
  "  remote [on | off | new-link]\n"
  "                             the runs on a phone or in any browser: what crashed, logs, and the apps live.\n"
  "                             Prints whether it's on and the link (anyone who has it can use the apps);\n"
  "                             new-link makes the old ones stop working\n"
  "  status                     whether SimRun is running\n"
  "  stop                       quit SimRun and every app in it\n"
  "  crash [<pid | app>] [-p <profile>] [--list]\n"
  "                             why an app crashed last, also when SimRun has quit; --list: all that are kept\n"
  "  log                        logs -f\n"
  "  skill [path | install [--project] [--claude] | install --dir <dir>]\n"
  "                             the skill that teaches coding agents to drive apps with simrun eval: print it,\n"
  "                             print its directory, or install it for agents in ~/.agents/skills/simrun\n"
  "                             (--project: ./.agents/skills/simrun; --dir: <dir>/simrun); --claude also links\n"
  "                             Claude Code's ~/.claude/skills/simrun (./.claude/skills/simrun) to it\n"
  "\n"
  "Every command but mcp takes --json (run: with --detach): one JSON object on stdout, errors included.\n"
  "Exit status: 0 done, 1 failed (a script threw, say), 2 wrong arguments, 3 SimRun isn't running, 4 no such app,\n"
  "5 timed out, 6 the app exited or crashed, 7 it couldn't be started, 8 reload: the change needs a rebuild and a\n"
  "relaunch. run without --detach: the app's own.\n";

static NSString *gCommand;

// What kUsageText says about a command, or nil. Its entries start with two spaces and the command: "  lock | unlock <app>".
static NSString *UsageOf(NSString *command) {
  NSMutableArray *found = [NSMutableArray array];
  BOOL about = NO;
  for (NSString *line in [@(kUsageText) componentsSeparatedByString:@"\n"]) {
    if (![line hasPrefix:@"   "]) {
      NSString *names = [line hasPrefix:@"  "] ? [line substringFromIndex:2] : @"";
      for (NSString *end in @[ @"<", @"[", @"  " ]) {
        names = [names componentsSeparatedByString:end][0];
      }
      about = [[names componentsSeparatedByString:@" "] containsObject:command];
    }
    if (about) {
      [found addObject:line];
    }
  }
  return found.count ? [found componentsJoinedByString:@"\n"] : nil;
}

static NSString *Overview(void);

int Usage(void) {
  NSString *usage = gCommand ? UsageOf(gCommand) : nil;
  if (gJSON) {
    return FailWith(Error(@"usage", @"wrong arguments (simrun help %@)", gCommand ?: @"lists them"), nil);
  }
  fprintf(stderr, "%s\n", (usage ? [@"wrong arguments, usage:\n" stringByAppendingString:usage] : Overview()).UTF8String);
  return kUsage;
}

// ---------------------------------------------------------------- commands
static NSString *Since(NSDate *date) {
  return date ? SRDescribeDuration(-date.timeIntervalSinceNow) : @"-";
}
// `list --all`: the apps of every SimRun on this Mac, and the booted simulators.
static int ListAll(void) {
  NSMutableArray *servers = [NSMutableArray array], *simulators = [NSMutableArray array];
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"PID", @"APP", @"DEVICE", @"RUNTIME", @"RUNS", @"UNUSED", @"MEMORY", @"OWNER", @"FOLDER" ]];
  for (NSDictionary *s in SRRunningServers()) {
    NSMutableArray *apps = [NSMutableArray array];
    [rows addObject:@[ [s[@"pid"] description], s[@"error"] ? @"SimRun (doesn't answer)" : @"SimRun", @"-", @"-", @"-", @"-",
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

static int List(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  if (!Parse(args, @{ @"--all": @"all" }, @[ @"--all" ], 0, 0, o, nil)) {
    return kUsage;
  }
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

// A request about one running app: { action, instance, profile }.
static NSMutableDictionary *About(NSString *action, NSString *instance, NSDictionary *options) {
  NSMutableDictionary *req = [@{ @"action": action, @"instance": instance } mutableCopy];
  req[@"profile"] = options[@"profile"];
  return req;
}

static int Quit(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile" }, nil, 1, 1, o, rest)) {
    return kUsage;
  }
  NSDictionary *reply = Request(About(@"quit", rest[0], o), NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"quit": @YES });
  }
  return kOK;
}

static int Show(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile" }, nil, 1, 1, o, rest)) {
    return kUsage;
  }
  NSDictionary *reply = Request(About(@"front", rest[0], o), NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"shown": @YES });
  }
  return kOK;
}

static int Hub(NSArray<NSString *> *args) {
  if (!Parse(args, @{}, nil, 0, 0, nil, nil)) {
    return kUsage;
  }
  NSDictionary *error = OpenInterface(SRIsPerson(SROwnerOf(getppid())));
  if (error) {
    return FailWith(error, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"shown": @YES });
  }
  return kOK;
}
static int Screenshot(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile", @"-o": @"output", @"--output": @"output", @"--scale": @"scale", @"--now": @"now" }, @[ @"--now" ], 1, 2, o, rest)) {
    return kUsage;
  }
  NSMutableDictionary *req = About(@"screenshot", rest[0], o);
  if (o[@"scale"] && [o[@"scale"] doubleValue] <= 0) {
    return FailWith(Error(@"usage", @"--scale takes the pixels per point, such as 1"), nil);
  }
  req[@"now"] = o[@"now"];
  req[@"scale"] = o[@"scale"] ? @([o[@"scale"] doubleValue]) : nil;
  NSDictionary *reply = Request(req, NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  NSData *png = reply[@"png"];
  NSString *out = o[@"output"] ?: rest.count > 1 ? rest[1] : nil;
  if (!out) {
    NSString *name = [rest[0] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if ([name rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound) {
      name = [@"pid-" stringByAppendingString:name];
    }
    out = [NSString stringWithFormat:@"%@%@.png", name, o[@"profile"] ? [@"-" stringByAppendingString:o[@"profile"]] : @""];
  }
  NSError *e = nil;
  if (![png writeToFile:out options:NSDataWritingAtomic error:&e]) {
    return Fail(@"cannot write %@: %@", out, e.localizedDescription);
  }
  if (gJSON) {
    PrintJSON(@{ @"path": AbsolutePath(out) });
  } else {
    Print(out);
  }
  return kOK;
}

// `pick`: answer a running app's file picker, or say what it asks for.
static int Pick(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile", @"--timeout": @"timeout", @"--cancel": @"cancel" }, @[ @"--cancel" ],
             1, NSUIntegerMax, o, rest)) {
    return kUsage;
  }
  BOOL cancel = [o[@"cancel"] isEqual:@YES];
  if (cancel && rest.count > 1) {
    return Usage();
  }
  double timeout = o[@"timeout"] ? [o[@"timeout"] doubleValue] : 10;
  NSMutableDictionary *req = About(@"pick", rest[0], o);
  req[@"timeout"] = @(timeout);
  req[@"cancel"] = o[@"cancel"];
  NSMutableArray *paths = [NSMutableArray array];
  for (NSString *p in [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    [paths addObject:AbsolutePath(p)];
  }
  if (paths.count) {
    req[@"paths"] = paths;
  }
  NSDictionary *reply = Ask(req, NO, timeout + 30, nil, nil);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (paths.count || cancel) {
    if (gJSON) {
      PrintJSON(@{ @"chosen": reply[@"chosen"] ?: @[], @"cancelled": @(cancel) });
      return kOK;
    }
    for (NSString *p in reply[@"chosen"]) {
      Print(p);
    }
    if (cancel) {
      Print(@"cancelled");
    }
    return kOK;
  }
  NSDictionary *picker = reply[@"picker"];
  if (gJSON) {
    PrintJSON(@{ @"picker": picker ?: NSNull.null });
  } else {
    Print(picker ? [NSString stringWithFormat:@"%@ has a file picker open: it %@", rest[0], picker[@"description"]]
                 : [NSString stringWithFormat:@"%@ has no file picker open", rest[0]]);
  }
  return picker ? kOK : kFailed;
}

// `inspect`: SimRun's copy of the app's layer tree (inspect.md).
static int Inspect(NSArray<NSString *> *args) {
  NSMutableArray *a = [args mutableCopy];
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  // --set <id> <key>=<json value>: change a layer's property
  NSUInteger setAt = [a indexOfObject:@"--set"];
  NSString *nid = nil, *assign = nil;
  NSDictionary *set = nil;
  if (setAt != NSNotFound) {
    if (setAt + 2 >= a.count) {
      return Usage();
    }
    nid = a[setAt + 1];
    assign = a[setAt + 2];
    [a removeObjectsInRange:NSMakeRange(setAt, 3)];
  }
  if (!Parse(a, @{ @"-p": @"profile", @"--profile": @"profile", @"--png": @"png", @"--watch": @"watch", @"--check": @"check", @"--3d": @"3d", @"--at": @"at" },
             @[ @"--watch", @"--check", @"--3d" ], 1, 1, o, rest)) {
    return kUsage;
  }
  if (assign) {
    NSRange eq = [assign rangeOfString:@"="];
    if (eq.location == NSNotFound || !nid.integerValue) {
      return Usage();
    }
    NSString *json = [assign substringFromIndex:NSMaxRange(eq)];
    id value = json.length ? [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:NULL] : nil;
    if (json.length && !value) {
      return FailWith(Error(@"usage", @"--set: %@ isn't JSON (a number, true/false, [r, g, b, a], [x, y]…)", json), nil);
    }
    set = value ? @{ @"id": @(nid.integerValue), @"key": [assign substringToIndex:eq.location], @"value": value }
                : @{ @"id": @(nid.integerValue), @"key": [assign substringToIndex:eq.location] };
  }
  BOOL watch = [o[@"watch"] isEqual:@YES], check = [o[@"check"] isEqual:@YES], explode = [o[@"3d"] isEqual:@YES];
  if ((check && (watch || o[@"png"])) || (explode && !o[@"png"]) || (set && (watch || check || o[@"png"])) || (o[@"at"] && (watch || check || set))) {
    return Usage();
  }
  if (o[@"at"] && [o[@"at"] rangeOfString:@"^[0-9.]+,[0-9.]+$" options:NSRegularExpressionSearch].location == NSNotFound) {
    return FailWith(Error(@"usage", @"--at: %@ isn't a point such as 200,300", o[@"at"]), nil);
  }
  if (set) {
    return Done(System(@"layer", rest[0], set, o), @"set");
  }
  NSMutableDictionary *req = About(@"inspect", rest[0], o);
  req[@"watch"] = o[@"watch"];
  req[@"check"] = o[@"check"];
  req[@"3d"] = o[@"3d"];
  req[@"png"] = o[@"png"] ? @YES : nil;
  req[@"layers"] = gJSON ? @YES : nil;
  req[@"at"] = [[o[@"at"] componentsSeparatedByString:@","] valueForKey:@"doubleValue"];
  NSDictionary *err = nil;
  int s = Connect(NO, &err);
  if (s < 0) {
    return FailWith(err, nil);
  }
  if (simrund_send(s, (__bridge CFDictionaryRef)WithAppPaths(req), NULL, 0)) {
    return Fail(@"send failed");
  }
  for (;;) {
    NSDictionary *msg = CFBridgingRelease(simrund_recv(s, NULL, NULL));
    if (!msg) {
      return watch ? 0 : Fail(@"lost connection to SimRun");
    }
    if (msg[@"error"]) {
      return FailWith(msg, nil);
    }
    NSString *tree = [msg[@"tree"] isKindOfClass:NSString.class] ? msg[@"tree"] : nil;
    if (tree && check) {
      NSString *before = [msg[@"before"] isKindOfClass:NSString.class] ? msg[@"before"] : @"";
      NSUInteger n = [tree componentsSeparatedByString:@"\n"].count - 1;
      if (gJSON) {
        BOOL same = [before isEqualToString:tree];
        PrintJSON(same ? @{ @"matches": @YES, @"layerCount": @(n) } : @{ @"matches": @NO, @"layerCount": @(n), @"live": before, @"fresh": tree });
        return same ? kOK : kFailed;
      }
      if ([before isEqualToString:tree]) {
        Print([NSString stringWithFormat:@"the live copy matches a fresh one (%lu layers)", (unsigned long)n]);
        return 0;
      }
      NSString *dir = NSTemporaryDirectory();
      NSString *f1 = [dir stringByAppendingPathComponent:@"simrun-inspect-live.txt"], *f2 = [dir stringByAppendingPathComponent:@"simrun-inspect-fresh.txt"];
      [before writeToFile:f1 atomically:YES encoding:NSUTF8StringEncoding error:nil];
      [tree writeToFile:f2 atomically:YES encoding:NSUTF8StringEncoding error:nil];
      Print(@"the live copy differs from a fresh one:");
      fflush(stdout);
      NSTask *diff = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/diff" arguments:@[ @"-u", f1, f2 ]];
      [diff waitUntilExit];
      return 1;
    }
    if (tree) {
      if (gJSON) {
        NSMutableDictionary *found = [@{ @"layers": msg[@"layers"] ?: @[] } mutableCopy];
        found[@"elements"] = msg[@"elements"];
        PrintJSON(found);
      } else {
        fputs(tree.UTF8String, stdout);
      }
      fflush(stdout);
      if (o[@"png"]) {
        NSData *png = [msg[@"png"] isKindOfClass:NSData.class] ? msg[@"png"] : nil;
        if (!png || ![png writeToFile:o[@"png"] atomically:YES]) {
          return Fail(@"cannot write %@", o[@"png"]);
        }
        fprintf(stderr, "saved %s\n", [o[@"png"] UTF8String]);
      }
      if (!watch) {
        return 0;
      }
    } else if ([msg[@"changes"] isKindOfClass:NSString.class]) {
      if (gJSON) {
        PrintJSON(@{ @"changes": msg[@"changes"] });
      } else {
        Print(msg[@"changes"]);
      }
      fflush(stdout);
      if (ferror(stdout)) {   // nobody reads it any more
        return kOK;
      }
    }
  }
}

static BOOL Listens(NSString *socketPath) {
  struct sockaddr_un address;
  if (simrund_socket_addr(socketPath.UTF8String, &address)) {
    return NO;
  }
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  BOOL listens = connect(fd, (struct sockaddr *)&address, sizeof address) == 0;
  close(fd);
  return listens;
}

static int WebInspector(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile" }, nil, 1, 1, o, rest)) {
    return kUsage;
  }
  o[@"action"] = @"webinspector";
  o[@"instance"] = rest[0];
  NSDictionary *reply = Request(o, NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  for (int i = 0; !Listens(reply[@"socket"]); i++) {
    if (i == 100) {
      return Fail(@"The web inspector doesn't listen at %@", reply[@"socket"]);
    }
    usleep(100000);
  }
  if (gJSON) {
    PrintJSON(@{ @"socket": reply[@"socket"] });
  } else {
    Print(reply[@"socket"]);
  }
  return kOK;
}

static int Profiles(NSArray<NSString *> *args) {
  NSMutableArray *rest = [NSMutableArray array];
  BOOL delete = [args.firstObject isEqualToString:@"delete"];
  if (!Parse(delete ? [args subarrayWithRange:NSMakeRange(1, args.count - 1)] : args, @{}, nil, delete ? 2 : 0, delete ? NSUIntegerMax : 1, nil, rest)) {
    return kUsage;
  }
  NSMutableDictionary *req = [@{ @"action": @"profiles" } mutableCopy];
  req[@"delete"] = delete ? [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)] : nil;
  req[@"app"] = rest.firstObject;
  NSDictionary *reply = Request(req, YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (delete) {
    NSArray *deleted = reply[@"deleted"], *running = reply[@"running"], *problems = reply[@"problems"] ?: @[];
    if (running.count) {
      problems = [problems arrayByAddingObject:[NSString stringWithFormat:@"%@ is running in %@: quit it there first", reply[@"id"], [running componentsJoinedByString:@", "]]];
    }
    if (problems.count) {
      return FailWith(Error(@"failed", @"%@", [problems componentsJoinedByString:@"\n"]), @{ @"deleted": deleted });
    }
    if (gJSON) {
      PrintJSON(@{ @"deleted": deleted });
    } else {
      Print([@"deleted " stringByAppendingString:[deleted componentsJoinedByString:@", "]]);
    }
    return kOK;
  }
  if (gJSON) {
    PrintJSON(@{ @"apps": reply[@"apps"] });
    return kOK;
  }
  for (NSDictionary *a in reply[@"apps"]) {
    NSArray *p = a[@"profiles"];
    Print([NSString stringWithFormat:@"%@: %@", a[@"id"], p.count ? [p componentsJoinedByString:@", "] : @"(none)"]);
  }
  return kOK;
}

static int Runtimes(NSArray<NSString *> *args) {
  if (!Parse(args, @{}, nil, 0, 0, nil, nil)) {
    return kUsage;
  }
  NSDictionary *reply = Request(@{ @"action": @"runtimes" }, YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"runtimes": reply[@"runtimes"] });
    return kOK;
  }
  NSMutableArray *rows = [NSMutableArray array];
  for (NSDictionary *r in reply[@"runtimes"]) {
    [rows addObject:@[ [r[@"current"] boolValue] ? @"*" : @" ", r[@"name"], r[@"root"] ]];
  }
  PrintTable(rows);
  return kOK;
}

static int Devices(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  if (!Parse(args, @{ @"-r": @"runtime", @"--runtime": @"runtime" }, nil, 0, 0, o, nil)) {
    return kUsage;
  }
  NSMutableDictionary *req = [@{ @"action": @"devices" } mutableCopy];
  req[@"runtime"] = o[@"runtime"];
  NSDictionary *reply = Request(req, YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"runtime": reply[@"runtime"], @"devices": reply[@"devices"] });
    return kOK;
  }
  Print([NSString stringWithFormat:@"%@:", reply[@"runtime"]]);
  NSMutableArray *rows = [NSMutableArray array];
  for (NSDictionary *d in reply[@"devices"]) {
    [rows addObject:@[ [d[@"default"] boolValue] ? @"*" : @" ", d[@"name"],
                       [NSString stringWithFormat:@"%@x%@ @%gx", d[@"width"], d[@"height"], [d[@"scale"] doubleValue]], d[@"identifier"] ]];
  }
  PrintTable(rows);
  return kOK;
}

static int Status(NSArray<NSString *> *args) {
  if (!Parse(args, @{}, nil, 0, 0, nil, nil)) {
    return kUsage;
  }
  NSDictionary *reply = Request(@{ @"action": @"status" }, NO);
  BOOL off = [reply[@"code"] isEqual:@"not_running"];
  if (reply[@"error"] && !off) {
    return FailWith(reply, nil);
  }
  long n = [reply[@"instances"] longValue];
  if (gJSON) {
    PrintJSON(off ? @{ @"running": @NO, @"app": SROwnApp() ?: @"" } : @{ @"running": @YES, @"app": SROwnApp() ?: @"", @"pid": reply[@"pid"], @"runtime": reply[@"runtime"], @"appCount": @(n) });
  } else {
    Print(off ? @"not running" : [NSString stringWithFormat:@"running (pid %@), %@, %ld app%s", reply[@"pid"], reply[@"runtime"], n, n == 1 ? "" : "s"]);
    Print(SROwnApp() ?: @"SimRun.app not found");
  }
  return off ? kNotRunning : kOK;
}

static int Remote(NSArray<NSString *> *args) {
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{}, nil, 0, 1, nil, rest)) {
    return kUsage;
  }
  NSString *sub = rest.firstObject;
  NSMutableDictionary *req = [@{ @"action": @"remote" } mutableCopy];
  if ([sub isEqualToString:@"on"]) {
    req[@"enable"] = @YES;
  } else if ([sub isEqualToString:@"off"]) {
    req[@"enable"] = @NO;
  } else if ([sub isEqualToString:@"new-link"]) {
    req[@"reset"] = @YES;
  } else if (sub) {
    return Usage();
  }
  NSDictionary *reply = Request(req, [sub isEqualToString:@"on"]);   // turning it on starts SimRun
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(reply);
    return kOK;
  }
  if (![reply[@"enabled"] boolValue]) {
    Print(@"off");
    return kOK;
  }
  long n = [reply[@"viewers"] longValue];
  Print([NSString stringWithFormat:@"on, port %@, %ld viewer%s\n%@\n%@ (on this Mac)", reply[@"port"], n, n == 1 ? "" : "s",
                                   reply[@"link"], reply[@"localLink"]]);
  return kOK;
}

// Also when no server runs, or an older one is retired first: the interface then doesn't start one for the phone (docs/remote.md).
static BOOL KeepStopped(NSArray<NSString *> *args) {
  if (!Parse(args, @{}, nil, 0, 0, nil, nil)) {
    return NO;
  }
  char stopped[1024];
  simrund_stopped_path(stopped, sizeof stopped);
  close(open(stopped, O_CREAT | O_WRONLY | O_CLOEXEC, 0600));
  return YES;
}
static int Stop(NSArray<NSString *> *args) {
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

// `log`: what `logs -f` without an app does, by its older name.
static int Log(NSArray<NSString *> *args) {
  return args.count ? Usage() : Logs(@[ @"-n", @"50", @"-f" ]);
}

// ---------------------------------------------------------------- main
static const struct {
  const char *name;
  int (*run)(NSArray<NSString *> *args);
  const char *does;   // in simrun help; NULL: named there by another
} kCommands[] = {
  { "run", Run, "run an app; --detach leaves it running, --headless without a window" },
  { "eval", Eval, "run a script in an app: read the screen, tap, type, expect; --snapshot prints the screen" },
  { "screenshot", Screenshot, "save the screen of an app" },
  { "diff", Diff, "whether two screenshots show the same, and where not" },
  { "capture", Capture, "pictures of many states, devices and settings at once; compare with earlier ones" },
  { "set", Set, "change appearance, text size, orientation, time zone, status bar and more" },
  { "logs", Logs, "what an app has written, and why it exited" },
  { "crash", Crash, "why an app crashed last" },
  { "list", List, "the running apps" },
  { "relaunch", Relaunch, "quit an app and run it again as it was" },
  { "build", Build, "build as xcodebuild does, in a fraction of the time" },
  { "reload", Reload, "put edited Swift files into a running app" },
  { "quit", Quit, "quit an app" },
  { "test", Test, "run XCTest, Swift Testing and UI tests" },
  { "state", State, "save, restore and delete an app's data" },
  { "profiles", Profiles, "the separate data containers of an app; delete them" },
  { "devices", Devices, "the device types to run as" },
  { "runtimes", Runtimes, "the installed iOS and watchOS runtimes" },
  { "openurl", OpenURL, "open a URL in an app" },
  { "push", Push, "push a notification to an app" },
  { "notifications", Notifications, "what an app has scheduled and got; tap one" },
  { "privacy", Privacy, "an app's permissions" },
  { "location", Location, "where the device is" },
  { "background", Background, "move an app to the background; also foreground, lock, unlock" },
  { "foreground", Foreground, NULL },
  { "lock", Lock, NULL },
  { "unlock", Foreground, NULL },
  { "memory-warning", MemoryWarning, "send an app a memory warning" },
  { "background-tasks", BackgroundTasks, "an app's BGTaskScheduler requests; run one" },
  { "widgets", Widgets, "an app's widgets; draw their timelines" },
  { "intents", Intents, "an app's App Intents" },
  { "intent", Intent, "perform an App Intent" },
  { "store", Store, "test purchases" },
  { "icloud", ICloud, "sign a profile in to an account of the key-value store" },
  { "addmedia", AddMedia, "add photos, videos and contacts" },
  { "pick", Pick, "answer an app's file picker" },
  { "inspect", Inspect, "the layer tree of an app" },
  { "webinspector", WebInspector, "the socket for WebKit's inspectors" },
  { "show", Show, "open an app's window" },
  { "hub", Hub, "open a window with all apps and simulators" },
  { "remote", Remote, "use the running apps from a web browser" },
  { "mcp", MCP, "serve all this as an MCP server" },
  { "skill", Skill, "print or install the skill for coding agents" },
  { "status", Status, "whether SimRun is running" },
  { "stop", Stop, "quit SimRun and every app in it" },
  { "log", Log, NULL },
};
enum { kCommandCount = sizeof kCommands / sizeof *kCommands };

static NSString *Overview(void) {
  NSMutableString *s = [NSMutableString stringWithString:@"usage: simrun <command> [options]\n\n"];
  for (int i = 0; i < kCommandCount; i++) {
    if (kCommands[i].does) {
      [s appendFormat:@"  %-18s%s\n", kCommands[i].name, kCommands[i].does];
    }
  }
  [s appendString:@"\nsimrun help <command> has its options, simrun help all everything. The skill (simrun skill) has examples.\n"];
  return s;
}

// For who takes simrun for simctl or a command line of Playwright's.
static NSString *Meant(NSString *command) {
  NSString *script = @"simrun eval <app> 'await app.getByRole(\"button\", { name: \"Save\" }).tap()'";
  NSString *run = @"simrun run --detach <App.app>";
  NSDictionary *meant = @{
    @"tap": script, @"click": script, @"type": script, @"fill": script, @"press": script, @"swipe": script, @"scroll": script, @"wait": script,
    @"snapshot": @"simrun eval <app> --snapshot", @"launch": run, @"install": run, @"boot": run, @"open": run,
    @"terminate": @"simrun quit <app>", @"kill": @"simrun quit <app>", @"uninstall": @"simrun profiles", @"ui": @"simrun set <app>",
    @"record": @"simrun eval <app> --video <file.mp4>", @"version": @"simrun status", @"--version": @"simrun status",
  };
  return meant[command] ? [@"do that with " stringByAppendingString:meant[command]] : @"simrun help lists them";
}

static int Help(NSArray<NSString *> *args) {
  NSString *command = args.firstObject, *usage = !command ? Overview() : [command isEqual:@"all"] ? @(kUsageText) : UsageOf(command);
  if (!usage) {
    return FailWith(Error(@"usage", @"unknown command %@: %@", command, Meant(command)), nil);
  }
  puts(usage.UTF8String);
  return kOK;
}

int main(int argc, char **argv) {
  @autoreleasepool {
    signal(SIGPIPE, SIG_IGN);
    if ([@(argv[0]).lastPathComponent isEqualToString:SRRecorderName]) {
      return SRRecordService(argc, argv);
    }
    if (argc < 2) {
      return Usage();
    }
    if (argc == 3 && !strcmp(argv[1], "build-server")) {
      return SRServeBuilds(@(argv[2]));
    }
    NSString *cmd = @(argv[1]);
    NSMutableArray<NSString *> *args = [NSMutableArray array];
    for (int i = 2; i < argc; i++) {
      [args addObject:@(argv[i])];
    }
    for (int i = 0; i < kCommandCount; i++) {
      if (!strcmp(kCommands[i].name, argv[1])) {
        gCommand = cmd;
        BOOL help = [args isEqual:@[ @"--help" ]] || [args isEqual:@[ @"-h" ]];
        if (help && kCommands[i].run != Test) {   // which has a page of its own
          return Help(@[ cmd ]);
        }
        if (kCommands[i].run == Stop && !KeepStopped(args)) {
          return kUsage;
        }
        FollowServer(argv);
        return kCommands[i].run(args);
      }
    }
    if ([cmd isEqualToString:@"help"] || [cmd isEqualToString:@"-h"] || [cmd isEqualToString:@"--help"]) {
      return Help(args);
    }
    gJSON = [args containsObject:@"--json"];
    return FailWith(Error(@"usage", @"unknown command %@: %@", cmd, Meant(cmd)), nil);
  }
}
