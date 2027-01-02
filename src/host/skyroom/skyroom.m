// skyroom — SkyRoom's command line: run iOS-Simulator apps in SkyRoom and manage them. A client of SkyRoom.app over its Unix
// socket (skyroomd_proto.h); `run` starts SkyRoom, headless, when it isn't running. `skyroom help` lists the commands.
//
// A command is a Command next to its code (command.h) and a name here, in the order of `skyroom help`.
#import "client.h"
#import "build/build.h"
#import "running/running.h"

#define COMMANDS(X) \
  X(Run) X(Eval) X(Screenshot) X(Diff) X(Sheet) X(Capture) X(Set) X(Logs) X(Crash) X(List) X(Relaunch) X(Build) X(Reload) \
  X(Quit) X(Test) X(StateSave) X(StateRestore) X(StateImport) X(StateList) X(StateDelete) X(Profiles) X(ProfilesList) \
  X(ProfilesDelete) X(Devices) X(Runtimes) X(OpenURL) X(Push) X(Notifications) X(Privacy) X(Location) \
  X(Background) X(Foreground) X(Lock) X(Unlock) X(MemoryWarning) X(BackgroundTasks) X(Widgets) X(Intents) \
  X(Intent) X(Store) X(ICloud) X(AddMedia) X(Pick) X(Inspect) X(WebInspector) X(Show) X(Hub) X(Skill) X(Status) \
  X(Stop) X(Log)

#define DECLARE(name) extern const Command name##Command;
#define POINTER(name) &name##Command,
COMMANDS(DECLARE)
const Command *const kCommands[] = { COMMANDS(POINTER) NULL };

// For who takes skyroom for simctl or a command line of Playwright's.
static NSString *Meant(NSString *command) {
  NSString *script = @"skyroom eval <app> 'await app.getByRole(\"button\", { name: \"Save\" }).tap()'";
  NSString *run = @"skyroom run --detach <App.app>";
  NSDictionary *meant = @{
    @"tap": script, @"click": script, @"type": script, @"fill": script, @"press": script, @"swipe": script, @"scroll": script, @"wait": script,
    @"snapshot": @"skyroom eval <app> --snapshot", @"launch": run, @"install": run, @"boot": run, @"open": run,
    @"terminate": @"skyroom quit <app>", @"kill": @"skyroom quit <app>", @"uninstall": @"skyroom profiles", @"ui": @"skyroom set <app>",
    @"record": @"skyroom eval <app> --video <file.mp4>", @"version": @"skyroom --version",
  };
  return meant[command] ? [@"do that with " stringByAppendingString:meant[command]] : @"skyroom help lists them";
}

static int Unknown(NSString *command) {
  return FailWith(Error(@"usage", @"unknown command %@: %@", command, Meant(command)), nil);
}

static int Help(NSArray<NSString *> *words) {
  const Command *command = FindCommand(words);
  NSString *name = command ? command->name : words.firstObject;
  NSString *text = !words.count ? Overview() : [name isEqual:@"all"] ? HelpForAll() : HelpFor(name);
  if (!text) {
    return Unknown(name);
  }
  puts(text.UTF8String);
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
    NSMutableArray<NSString *> *words = [NSMutableArray array];
    for (int i = 1; i < argc; i++) {
      [words addObject:@(argv[i])];
    }
    NSString *first = words[0];
    if ([first isEqual:@"--version"]) {
      FollowServer(argv);
      NSString *app = SROwnApp();
      Print([NSString stringWithFormat:@"SkyRoom %@, %@%@", [NSBundle bundleWithPath:app].infoDictionary[@"CFBundleShortVersionString"] ?: @"?", app ?: @"without its SkyRoom.app", HandedOver()]);
      return kOK;
    }
    if ([@[ @"help", @"-h", @"--help" ] containsObject:first]) {
      return Help([words subarrayWithRange:NSMakeRange(1, words.count - 1)]);
    }
    gCommand = FindCommand(words);
    if (!gCommand) {
      gJSON = [words containsObject:@"--json"];
      if ([words containsObject:@"-h"] || [words containsObject:@"--help"]) {
        return Help(@[ first ]);
      }
      if (!HelpFor(first)) {
        return Unknown(first);
      }
      FollowServer(argv);
      return WrongUsage(first, nil);
    }
    NSUInteger named = [gCommand->name componentsSeparatedByString:@" "].count;
    NSMutableDictionary *options = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *arguments = [NSMutableArray array];
    BOOL help = NO;
    NSString *problem = Parse(gCommand, [words subarrayWithRange:NSMakeRange(named, words.count - named)], options, arguments, &help);
    if (help) {
      return Help(@[ gCommand->name ]);
    }
    FollowServer(argv);   // before what is wrong here is told: it may not be wrong there
    if (problem) {
      return FailWith(Error(@"usage", @"%@", problem), nil);
    }
    if (arguments.count > gCommand->most) {
      NSString *most = !gCommand->most ? @"no argument" : gCommand->most == 1 ? @"one argument" : [NSString stringWithFormat:@"%lu arguments", gCommand->most];
      NSString *quote = options[@"device"] ? @". A device with spaces in its name needs quotes: -d \"iPhone Duo\"" : @"";
      return WrongUsage(gCommand->name, [NSString stringWithFormat:@"%@ takes %@, not %@%@", gCommand->name, most, [arguments componentsJoinedByString:@" and "], quote]);
    }
    if (arguments.count < gCommand->least) {
      return Usage();
    }
    return gCommand->run(options, arguments);
  }
}
