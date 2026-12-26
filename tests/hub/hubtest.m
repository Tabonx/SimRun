// Never show the window. Only the watch check talks to a server, on the check's socket.
#import "hub.h"
#import "sidebar.h"
#import "details.h"
#import "history.h"
#import "presentation.h"
#import "running/running.h"
#import "device/environment.h"
#import "interface/interface.h"
#import "interface/menubar.h"

@interface SRWatch (Check)
- (void)stop:(SRThing *)t ifUnused:(BOOL)unused completion:(void (^)(BOOL))completion;
- (void)take:(SRLook *)look apps:(NSArray *)apps of:(SRThings *)group;
@end

@interface SRHub (Check)
- (void)refresh;
- (NSArray<SRThing *> *)selection;
@end

@interface SampleWatch : SRWatch
@property SRThings *sample, *silent;
@end
@implementation SampleWatch
- (BOOL)ready {
  return YES;
}
- (NSArray *)groups {
  return _silent ? @[ _sample, _silent ] : @[ _sample ];
}
@end

static void Require(BOOL ok, NSString *what) {
  if (!ok) {
    fprintf(stderr, "FAIL %s\n", what.UTF8String);
    exit(1);
  }
}

static void Rules(void) {
  SRThings *group = [SRThings new];
  SRWatch *watch = [SRWatch new];
  SRLook *look = [SRLook now];
  NSMutableDictionary *item = [@{@"pid" : @(getpid()),
                                 @"title" : @"Sample",
                                 @"ready" : @YES,
                                 @"by" : @"agent",
                                 @"profile" : @"light",
                                 @"attached" : @NO,
                                 @"watched" : @NO,
                                 @"lastUsed" : [NSDate date]} mutableCopy];
  [watch take:look apps:@[ [item copy] ] of:group];
  SRThing *legacy = group.all.firstObject;
  Require(!legacy.canQuit && !legacy.canOpen && !legacy.leftBehind, @"A server without launch IDs is read only");
  Require(!SRCanQuit(@[]) && !SRCanQuit(@[ legacy ]), @"No quit for empty or read-only selections");
  unsigned int seed = 41;
  SRThing *previous = legacy;
  int launch = 1;
  for (int i = 0; i < 250; i++) {
    int flags = rand_r(&seed);
    BOOL again = flags & 1, person = flags & 2, attached = flags & 4, watched = flags & 8, idle = flags & 16;
    launch += again;
    item[@"launchID"] = @(launch).stringValue;
    item[@"by"] = person ? @"person" : @"agent";
    item[@"attached"] = @(attached);
    item[@"watched"] = @(watched);
    item[@"lastUsed"] = [NSDate dateWithTimeIntervalSinceNow:idle ? -899 : -901];
    [watch take:look apps:@[ [item copy] ] of:group];
    SRThing *t = group.all.firstObject;
    Require(t.canOpen && t.canQuit && [t.instance isEqual:item[@"launchID"]], @"The launch must be addressable");
    Require(t.needsConfirmation == (attached || (!person && idle)), @"Idle agents and waiting terminals need a question");
    Require(SRCanQuit(@[ t ]) && SRCanQuit(@[ t, legacy ]), @"A read-only run must not block Quit for the rest");
    Require([SRQuitLabel(@[ t, legacy ]) isEqual:SRQuitLabel(@[ t ])], @"Only runs that can quit need confirmation");
    Require([SRQuitLabel(@[ t ]) isEqual:t.needsConfirmation ? @"Quit…" : @"Quit"], @"The inspector must show when Quit asks");
    Require(t.leftBehind == (!idle && !attached && !watched), @"Only unused runs may be reviewed");
    Require((t == previous) == (!again && previous != legacy), @"A selection changed launches");
    Require(previous == t || (!previous.canQuit && !previous.canOpen), @"A replaced launch still takes commands");
    previous = t;
  }
}

static void Places(void) {
  NSDictionary *app = @{@"launchID" : @"a",
                        @"repository" : @"atlas",
                        @"branch" : @"main",
                        @"title" : @"Sample",
                        @"profile" : @"light",
                        @"device" : @"iPhone",
                        @"pid" : @10};
  SRThing *first = [SRThing ended:app];
  NSMutableDictionary *next = [app mutableCopy];
  next[@"launchID"] = @"b";
  next[@"profile"] = @"dark";
  next[@"pid"] = @11;
  SRThing *second = [SRThing ended:[next copy]];
  Require([[first subtitleAmong:@[ first ]] isEqual:@"atlas, main"], @"A single run needs only its checkout");
  Require([[first subtitleAmong:@[ first, second ]] isEqual:@"main · light"], @"Shared checkouts need a profile");
  Require([first matches:@"sample"] && [first matches:@"Main"] && [first matches:@"iphone"] && ![first matches:@"dark"] && [second matches:@"dark"], @"Search only matches this run");
  next[@"profile"] = @"light";
  SRThing *third = [SRThing ended:[next copy]];
  Require([[first subtitleAmong:@[ first, third ]] hasSuffix:@"pid 10"], @"Identical profiles and devices need the process");
}

// A run in a subfolder of <where>/atlas, a clone on main, as a record from before SimRun wrote its root.
static NSDictionary *Clone(NSString *where) {
  NSString *root = [NSProcessInfo.processInfo.environment[@"SIMRUN_DATA"] stringByAppendingPathComponent:[where stringByAppendingPathComponent:@"atlas"]];
  NSString *git = [root stringByAppendingPathComponent:@".git"], *sub = [root stringByAppendingPathComponent:@"app"];
  [NSFileManager.defaultManager createDirectoryAtPath:git withIntermediateDirectories:YES attributes:nil error:nil];
  [@"ref: refs/heads/main\n" writeToFile:[git stringByAppendingPathComponent:@"HEAD"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSDictionary *record = @{@"pid" : @(getpid()), @"launchID" : where, @"title" : @"Sample", @"repository" : @"atlas", @"branch" : @"main", @"folder" : @"atlas", @"cwd" : sub};
  NSDictionary *info = [SRThing ended:record].info;
  Require([info[@"root"] isEqual:root], @"A record without a root must find its work tree");
  return info;
}

static void Twins(void) {
  SampleWatch *watch = [SampleWatch new];
  watch.sample = [SRThings new];
  SRHub *hub = [[SRHub alloc] initWithWatch:watch];
  NSDictionary *one = Clone(@"one"), *two = Clone(@"two");
  [watch take:[SRLook now] apps:@[ one, two ] of:watch.sample];
  SRHistory *history = [hub valueForKey:@"history"];
  [history update:@[]];
  while (!history.ended) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
  [hub refresh];
  NSOutlineView *list = [hub valueForKeyPath:@"sidebar.list"];
  NSArray<SRThing *> *runs = watch.sample.all;
  for (SRThing *t in runs) {
    NSString *place = [NSString stringWithFormat:@"main (%@/atlas)", t.identifier];
    Require([[t subtitleAmong:runs] isEqual:place] && [t.details containsString:place], @"Two clones read the same");
    [list selectRowIndexes:[NSIndexSet indexSetWithIndex:[list rowForItem:t.checkoutKey]] byExtendingSelection:NO];
    [[hub valueForKey:@"grid"] selectAll:nil];
    Require([hub.selection isEqual:@[ t ]], @"Select All reached another clone");
  }
  NSMutableDictionary *switched = [one mutableCopy];
  switched[@"branch"] = @"feature/longer";
  [watch take:[SRLook now] apps:@[ switched, two ] of:watch.sample];
  Require([[runs[0] subtitleAmong:runs] isEqual:@"feature/longer (one/atlas)"], @"A card drawn before the next refresh");
  [list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
  NSDictionary *names = SRCheckoutNames([NSSet setWithArray:@[ @"a\n/x/p/a", @"a\n/y/p/a", @"a\n/p/a", @"b\n/x/p/a" ]]);
  NSDictionary *expected = @{@"a\n/x/p/a" : @"a (x/p/a)", @"a\n/y/p/a" : @"a (y/p/a)", @"a\n/p/a" : @"a (/p/a)", @"b\n/x/p/a" : @"b"};
  Require([names isEqual:expected], names.description);
}

static void CheckLog(SRRunDetails *details, SRThing *run, NSString *tail) {
  [details show:@[ run ]];
  NSTextField *log = [details valueForKey:@"log"];
  while (!log.stringValue.length) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
  Require([log.stringValue hasSuffix:tail], [NSString stringWithFormat:@"%@ log: %@", run.identifier, log.stringValue]);
}

static void Overview(void) {
  [NSApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
  SampleWatch *watch = [SampleWatch new];
  watch.sample = [SRThings new];
  SRLook *look = [SRLook now];
  NSMutableDictionary *solo = [@{@"pid" : @(getpid()), @"launchID" : @"first", @"repository" : @"solo", @"branch" : @"main"} mutableCopy];
  NSDictionary *other = @{@"pid" : @(getpid()), @"launchID" : @"other", @"repository" : @"other"};
  [watch take:look apps:@[ other, [solo copy] ] of:watch.sample];
  SRHub *hub = [[SRHub alloc] initWithWatch:watch];
  SRHistory *history = [hub valueForKey:@"history"];
  [history update:@[]];
  while (!history.ended) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
  [hub refresh];
  SRRunSidebar *sidebar = [hub valueForKey:@"sidebar"];
  NSOutlineView *list = [sidebar valueForKey:@"list"];
  NSCollectionView *grid = [hub valueForKey:@"grid"];
  NSString *key = watch.sample.all.lastObject.checkoutKey;
  NSInteger row = [list rowForItem:key];
  Require(row >= 0, @"Missing checkout");
  [list selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
  [grid selectAll:nil];
  Require(hub.selection.count == 1 && [hub.selection.firstObject.identifier isEqual:@"first"], @"Select All crossed checkouts");
  [watch take:look apps:@[ other ] of:watch.sample];
  [hub refresh];
  Require([sidebar.selection isEqual:key] && [[[sidebar valueForKey:@"counts"] objectForKey:key] isEqual:@0], @"The empty checkout lost its selection");
  Require([[hub valueForKeyPath:@"emptyTitle.stringValue"] isEqual:@"No runs in this checkout"], @"Missing empty checkout text");
  [grid selectAll:nil];
  Require(!hub.selection.count, @"Select All escaped the empty checkout");
  solo[@"launchID"] = @"second";
  [watch take:look apps:@[ other, solo ] of:watch.sample];
  [hub refresh];
  Require(!hub.selection.count && [hub.window.title isEqual:@"solo, main"], @"Relaunch moved the selection");
  [grid selectAll:nil];
  Require(hub.selection.count == 1 && [hub.selection.firstObject.identifier isEqual:@"second"], @"Select All after relaunch");
  [watch take:look apps:@[ other ] of:watch.sample];
  [hub refresh];
  [list selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
  Require([list rowForItem:key] == -1, @"Unselected empty checkout stayed in the sidebar");

  Require(history.ended.count == 50, @"Keep only 50 ended runs");
  Require([history.ended.firstObject.identifier isEqual:@"run3"], @"Newest 50 first, then crashes first");
  SRThing *lost = history.ended[1];
  Require([lost.identifier isEqual:@"run4"] && !lost.info[@"ended"] && [lost.info[@"crashed"] isEqual:@NO], @"Lost server: sort by the last output without inventing an end time");
  Require([history.ended[2].identifier isEqual:@"run52"] && [history.ended.lastObject.identifier isEqual:@"run5"], @"Oldest and newest recorded end");
  SRRunDetails *details = [hub valueForKey:@"details"];
  [details loadViewIfNeeded];
  CheckLog(details, lost, @"řádek\nlast");
  NSString *fields = [details valueForKeyPath:@"fields.stringValue"];
  Require([fields containsString:@"Ended with its server"] && ![fields containsString:@"Ended\t"], @"Unknown end in inspector");
  NSDictionary *byID = [NSDictionary dictionaryWithObjects:history.ended forKeys:[history.ended valueForKey:@"identifier"]];
  CheckLog(details, byID[@"run5"], @"řádek\nlast!");
  CheckLog(details, byID[@"run6"], @"The log now belongs to a newer run.");
  CheckLog(details, byID[@"run9"], @"The log now belongs to a newer run.");
  CheckLog(details, byID[@"run7"], @"bad ÿ\nlast");
  CheckLog(details, byID[@"run8"], [[@"Last log lines\n" stringByPaddingToLength:15 + 4095 withString:@"č" startingAtIndex:0] stringByAppendingString:@"!"]);
  Require(!hub.window.visible && !watch.watching, @"The check must stay offscreen");
}

// ---------------------------------------------------------------- the menu bar item
NSString *SRAppID(void) {
  return @"dev.simrun.hubtest";
}
NSUserDefaults *SRDefaults(void) {
  return NSUserDefaults.standardUserDefaults;
}
@implementation SRInterface
+ (SRInterface *)shared {
  return nil;
}
- (void)showAllRuns:(id)sender {
}
- (void)showSettings:(id)sender {
}
- (void)runApp:(id)sender {
}
- (void)settingsChanged {
}
@end

static void Menu(NSString *runs) {
  SampleWatch *watch = [SampleWatch new];
  NSMutableArray *apps = [NSMutableArray array];
  void (^run)(NSString *, NSTimeInterval, NSDictionary *) = ^(NSString *title, NSTimeInterval unused, NSDictionary *more) {
    NSMutableDictionary *app = [@{@"pid" : @(getpid()), @"launchID" : @(apps.count).stringValue, @"title" : title, @"by" : @"agent", @"profile" : @"list-dark", @"repository" : @"one", @"branch" : @"main",
                                  @"root" : @"/a/one", @"attached" : @NO, @"watched" : @NO, @"lastUsed" : [NSDate dateWithTimeIntervalSinceNow:-unused]} mutableCopy];
    [app addEntriesFromDictionary:more];
    [apps addObject:app];
  };
  for (int i = 0; i < 8; i++) {
    run([NSString stringWithFormat:@"App%d", i], i < 2 ? 5 : 300 + i, @{});
  }
  run(@"App0", 1, @{@"profile" : @"dark", @"by" : @"person"});
  run(@"App1", 2, @{@"root" : @"/b/one"});
  run(@"Left", 3600, @{});
  watch.sample = [SRThings new];
  [watch take:[SRLook now] apps:apps of:watch.sample];
  watch.silent = [SRThings new];
  [watch.silent setValue:@{@"place" : @"/tmp/two", @"pid" : @2} forKey:@"server"];
  [watch.silent setValue:@"server-2" forKey:@"identifier"];
  [watch.silent setValue:@NO forKey:@"answers"];
  [SRDefaults() removeObjectForKey:@"SeenCrashes"];
  SRCrashes *crashes = [[SRCrashes alloc] initWithRuns:runs];
  SRMenuBar *bar = [[SRMenuBar alloc] initWithWatch:watch crashes:crashes];
  void (^print)(void) = ^{
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    NSMenu *menu = [NSMenu new];
    [bar fill:menu];
    printf("%s\n", bar.summary.UTF8String);
    for (NSMenuItem *item in menu.itemArray) {
      NSString *line = @"";
      if (@available(macOS 14.4, *)) {
        line = item.subtitle ?: @"";
      }
      printf("%s | %s\n", item.separatorItem ? "-" : item.title.UTF8String, line.UTF8String);
    }
  };
  [crashes read];
  print();
  // Its details in the overview count as looking at it.
  [NSApplication sharedApplication];
  [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
  SRHub *hub = [[SRHub alloc] initWithWatch:watch];
  SRHistory *history = [hub valueForKey:@"history"];
  [history update:@[]];
  while (!history.ended) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
  [[hub valueForKey:@"sidebar"] select:@"Ended"];
  [hub setValue:@"Mine" forKey:@"showWhenRead"];
  [hub refresh];
  Require([[hub.selection valueForKey:@"identifier"] isEqual:@[ @"Mine" ]], @"The crash isn't selected");
  Require(![[hub valueForKey:@"split"] splitViewItems].lastObject.collapsed, @"The crash has no details");
  puts("== seen");
  print();
  [SRDefaults() removeObjectForKey:@"SeenCrashes"];
  Require(!hub.window.visible, @"The check must stay offscreen");
}

static void Watch(SRWatch *watch) {
  __block NSSet *said = [NSSet set];
  __block NSArray<SRThing *> *review;
  watch.wantsPicture = ^BOOL(SRThing *thing) {
    return ![thing.info[@"profile"] isEqual:@"hidden"];
  };
  __weak SRWatch *weakWatch = watch;
  watch.onChange = ^{
    NSMutableSet *lines = [NSMutableSet set];
    for (SRThings *g in weakWatch.groups) {
      if (g.server) {
        [lines addObject:[NSString stringWithFormat:@"server %@%@", g.server[@"pid"], g.answers ? @"" : @" no-answer"]];
      }
      for (SRThing *t in g.all) {
        NSString *state = @[ @"booting", @"running", @"stopping", @"ended" ][t.state];
        NSString *name = t.simulator ? t.info[@"name"] : t.info[@"profile"];
        [lines addObject:[NSString stringWithFormat:@"%@ %@ %@ pid=%d%@%@%@", name, t.simulator ? t.info[@"udid"] : t.identifier, state, t.pid,
                                                    t.picture ? @" picture" : @"", g.answers ? @"" : @" no-answer", t.leftBehind ? @" unused" : @""]];
      }
    }
    for (NSString *line in lines) {
      if (![said containsObject:line]) {
        printf("+ %s\n", line.UTF8String);
      }
    }
    for (NSString *line in said) {
      if (![lines containsObject:line]) {
        printf("- %s\n", line.UTF8String);
      }
    }
    fflush(stdout);
    said = lines;
  };
  watch.watching = YES;
  dispatch_async(dispatch_get_global_queue(0, 0), ^{
    char line[1000];
    while (fgets(line, sizeof line, stdin)) {
      NSString *command = [@(line) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
      dispatch_sync(dispatch_get_main_queue(), ^{
        if ([command isEqual:@"race"]) {
          SRThing *t = watch.leftBehind.firstObject;
          Require(t != nil, @"No unused run to check");
          NSString *socket = t.group.server[@"socket"];
          for (id guard in @[ @"900", @NO, @YES, @0, @(-1) ]) {
            NSDictionary *reply = SRAskServer(socket, @{@"action" : @"quit", @"instance" : t.instance, @"ifUnused" : guard}, 3);
            Require([reply[@"code"] isEqual:@"usage"], @"An invalid guard must never become an unconditional quit");
          }
          // The server sees a run used less than 15 minutes ago, even though the review included it.
          NSTimeInterval threshold = kSRLeftBehind;
          kSRLeftBehind = 900;
          [watch stop:t
              ifUnused:YES
            completion:^(BOOL stopped) {
              kSRLeftBehind = threshold;
              Require(!stopped && t.state == SRThingRunning && !t.problem && t.canQuit, @"A kept run must return to normal");
              puts("guard kept the run");
              fflush(stdout);
            }];
        } else if ([command isEqual:@"review"]) {
          review = watch.leftBehind;
        } else if ([command isEqual:@"confirm"]) {
          [watch stopUnused:review
                       kept:^(NSArray *kept) {
                         printf("checked, kept %lu\n", (unsigned long)kept.count);
                         fflush(stdout);
                       }];
        }
        for (SRThings *g in watch.groups) {
          if ([command isEqual:@"force-server"] && g.server) {
            [watch forceServer:g];
          }
          for (SRThing *t in g.all) {
            if ([command isEqual:[@"stop " stringByAppendingString:t.simulator ? t.name : t.identifier]]) {
              [watch stop:t];
            }
          }
        }
        printf("did %s\n", command.UTF8String);
        fflush(stdout);
      });
    }
    exit(0);
  });
  [NSRunLoop.mainRunLoop run];
}

int main(int argc, char **argv) {
  @autoreleasepool {
    NSString *what = argc > 1 ? @(argv[1]) : @"";
    if ([what isEqual:@"rules"]) {
      Rules();
      Places();
      Overview();
      Twins();
      return 0;
    }
    if ([what isEqual:@"menu"] && argc > 2) {
      Menu(@(argv[2]));
      return 0;
    }
    NSUserDefaults *options = NSUserDefaults.standardUserDefaults;
    NSString *socket = [options stringForKey:@"socket"], *prefix = [options stringForKey:@"simulators"];
    kSRLeftBehind = [options doubleForKey:@"unused"] ?: kSRLeftBehind;
    SRWatch *watch = [SRWatch new];
    watch.sees = ^BOOL(NSDictionary *found) {
      return found[@"socket"] ? [found[@"socket"] isEqual:socket] : prefix && [found[@"name"] hasPrefix:prefix];
    };
    Watch(watch);
  }
}
