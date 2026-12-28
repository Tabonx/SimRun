// Never show the window. Only the watch check talks to a server, on the check's socket.
#import "hub.h"
#import "sidebar.h"
#import "details.h"
#import "history.h"
#import "presentation.h"
#import "running/running.h"
#import "apppage.h"
#import "apps/appdata.h"
#import "device/environment.h"
#include "keychain.h"
#import "run/sheet.h"
#import "run/chooser.h"
#import "run/question.h"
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

@interface SRDataQuestion (Check)
- (SRDataLoss *)loss;
- (NSString *)textFor:(SRDataLoss *)loss ending:(NSArray<NSDictionary *> *)runs;
@end
@interface SRRunSheet (Check)
- (instancetype)initWithRun:(SRRun *)run builds:(NSArray<SRBuild *> *)builds;
- (void)update;
- (void)changed:(NSControl *)sender;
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

// Has it read the ended runs and the builds, as it does in the window.
static void Load(SRHub *hub) {
  SRHistory *history = [hub valueForKey:@"history"];
  SRApps *apps = [hub valueForKey:@"apps"];
  [history update:@[]];
  [apps lookBeside:history.folders];
  while (!history.ended || !apps.all) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
  [hub refresh];
}

static void Twins(void) {
  SampleWatch *watch = [SampleWatch new];
  watch.sample = [SRThings new];
  SRHub *hub = [[SRHub alloc] initWithWatch:watch];
  NSDictionary *one = Clone(@"one"), *two = Clone(@"two");
  [watch take:[SRLook now] apps:@[ one, two ] of:watch.sample];
  Load(hub);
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

// ---------------------------------------------------------------- running an app
static void Options(void) {
  SRRunOptions *o = [SRRunOptions optionsFor:@"dev.test" profile:nil];
  Require(!o.words.count && !o.lines.count && !o.problem, @"An app starts without options");
  o.arguments = @"-a \"two words\" it\\'s '' 'a\\b'";
  o.environment = @"A=1\n\n B=x=y \n";
  NSArray *words = @[ @"-a", @"two words", @"it's", @"", @"a\\b" ];
  Require([o.words isEqual:words], o.words.description);
  Require([o.lines isEqual:@{@"A" : @"1", @"B" : @"x=y"}] && !o.problem, o.lines.description);
  o.variables[@"NETWORK_CONDITIONS"] = @"offline";
  [o keepFor:@"dev.test" profile:nil];
  Require([[SRRunOptions optionsFor:@"dev.test" profile:@"dark"].variables isEqual:o.variables], @"A profile without options starts with those of Default");
  [[SRRunOptions new] keepFor:@"dev.test" profile:@"dark"];
  Require(![SRRunOptions optionsFor:@"dev.test" profile:@"dark"].variables.count, @"Restored defaults must stay");
  [SRRunOptions forget:@"dev.test" profile:@"dark"];
  Require([[SRRunOptions optionsFor:@"dev.test" profile:@"dark"].words isEqual:words], @"A deleted profile's options stay");
  o.environment = @"A=1\n=2";
  Require([o.problem isEqual:@"=2"], @"A line without a name");
  [SRRunOptions forget:@"dev.test" profile:nil];
  Require(![SRRunOptions optionsFor:@"dev.test" profile:nil].words.count, @"Forgotten");
}

static void Deleted(void) {
  NSDictionary *profile = @{@"action" : @"profiles", @"app" : @"dev.test", @"delete" : @[ @"dark" ]};
  NSDictionary *state = @{@"action" : @"state", @"do" : @"delete", @"app" : @"dev.test", @"name" : @"signed-in"};
  Require(!SRWhyNotDeleted(profile, @{@"id" : @"dev.test", @"deleted" : @[ @"dark" ]}), @"A deleted profile");
  Require(!SRWhyNotDeleted(state, @{@"id" : @"dev.test", @"name" : @"signed-in"}), @"A deleted state");
  for (NSDictionary *asked in @[ profile, state ]) {
    NSString *why = SRWhyNotDeleted(asked, @{@"error" : @"No", @"code" : @"failed", @"deleted" : @[]});
    Require([why isEqual:@"No"], why);
    Require(SRWhyNotDeleted(asked, @{}) && SRWhyNotDeleted(asked, nil), @"A reply that doesn't say it is deleted");
  }
  NSString *why = SRWhyNotDeleted(profile, @{@"id" : @"dev.test", @"deleted" : @[], @"running" : @[ @"dark" ]});
  Require([why containsString:@"A run is using it"], @"A server from before the update has no error for a running profile");
}

static NSString *Build(NSString *app, NSString *where, NSTimeInterval age) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *to = [NSProcessInfo.processInfo.environment[@"SIMRUN_DATA"] stringByAppendingFormat:@"/%@/Debug-iphonesimulator/%@", where, app.lastPathComponent];
  [fm createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [fm copyItemAtPath:app toPath:to error:nil];
  [fm setAttributes:@{NSFileModificationDate : [NSDate dateWithTimeIntervalSinceNow:-age]} ofItemAtPath:[SRAppInfo infoWithPath:to].executablePath error:nil];
  return to;
}
static NSString *Shown(SRRunSheet *sheet, NSString *key) {
  return [[sheet valueForKey:key] title];
}
@interface Pressed : NSObject
@property NSString *title;
@end
@implementation Pressed
- (void)press:(NSButton *)button {
  _title = button.title;
}
@end
// What `key` presses in it. A key that nothing takes beeps.
static NSString *Pressing(NSAlert *alert, NSString *key) {
  Pressed *pressed = [Pressed new];
  for (NSButton *button in alert.buttons) {
    button.target = pressed;
    button.action = @selector(press:);
  }
  [alert layout];
  [alert.window performKeyEquivalent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:alert.window.windowNumber context:nil
                                                    characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:[key isEqual:@"\r"] ? 36 : 53]];
  return pressed.title;
}
static void AppGroup(NSString *folder, NSString *name, NSString *creator) {
  NSString *path = [folder stringByAppendingPathComponent:name];
  [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
  [@{@"MCMMetadataIdentifier" : name, @"MCMMetadataCreator" : creator} writeToFile:[path stringByAppendingPathComponent:SRContainerMetadata] atomically:YES];
}
// What is asked before the data of a profile is replaced: all that goes with it, also if the app has no container.
static void Questions(NSString *identifier) {
  SRDataQuestion *question = [SRDataQuestion new];
  question.identifier = identifier;
  question.profile = @"unused";
  question.socket = @"/nowhere";
  __block SRDataAnswer answer = SRDataCancel;
  [question askOn:nil then:^(SRDataAnswer a) {
    answer = a;
  }];
  Require(answer == SRDataReplace, @"A profile without data needs no question");
  question.profile = nil;
  Require([[question textFor:question.loss ending:@[]] hasSuffix:@", will be deleted.\n\nThe app starts without data."], [question textFor:question.loss ending:@[]]);

  NSString *container = question.loss.container, *data = [SREnvironment dataDirectory], *groups = [data stringByAppendingPathComponent:SRAppGroupsFolder];
  [NSFileManager.defaultManager removeItemAtPath:container error:nil];
  Require(question.loss.isNothing, @"Nothing is left");
  AppGroup(groups, @"group.other", @"dev.other");
  Require(question.loss.isNothing, @"Another app's group stays");
  AppGroup(groups, @"group.own", identifier);
  Require(!question.loss.isNothing && [[question textFor:question.loss ending:@[]] isEqual:@"What is in group.own will be deleted, also for other apps that use it.\n\nThe app starts without data."],
          [question textFor:question.loss ending:@[]]);
  NSString *state = [SRStatesOf(identifier) stringByAppendingPathComponent:@"signed-in"];
  AppGroup([state stringByAppendingPathComponent:@"iOS/Groups"], @"group.other", identifier);
  [@{@"savedAt" : [NSDate date], @"profile" : @"dark"} writeToFile:[state stringByAppendingPathComponent:@"Info.plist"] atomically:YES];
  question.state = @"signed-in";
  Require([[question textFor:question.loss ending:@[]] hasPrefix:@"What is in group.other, group.own will be deleted, also for other apps that use it.\n\nThe state “signed-in” from dark, saved "], [question textFor:question.loss ending:@[]]);
  question.state = nil;
  for (NSString *group in @[ @"group.other", @"group.own" ]) {
    [NSFileManager.defaultManager removeItemAtPath:[groups stringByAppendingPathComponent:group] error:nil];
  }
  srkc_transact([data stringByAppendingPathComponent:@SRKC_FILE], YES, ^BOOL(NSMutableArray<NSMutableDictionary *> *items) {
    [items addObject:[@{@"class" : @"genp", @"uuid" : @"1", @"creator" : identifier} mutableCopy]];
    [items addObject:[@{@"class" : @"genp", @"uuid" : @"2", @"creator" : @"dev.other"} mutableCopy]];
    return YES;
  });
  Require(!question.loss.isNothing && [[question textFor:question.loss ending:@[]] hasPrefix:@"1 keychain item will be deleted.\n\n"], [question textFor:question.loss ending:@[]]);
  [NSFileManager.defaultManager removeItemAtPath:SRStatesOf(identifier) error:nil];
}
static void AppPage(NSString *app) {
  for (NSString *instead in @[ @"", @"Run in a New Profile" ]) {
    NSAlert *alert = SRDeletingAlert(@"Delete it?", @"All of it.", @"Delete", instead.length ? instead : nil);
    Require([Pressing(alert, @"\r") isEqual:instead.length ? instead : @"Cancel"], @"Return must take the safe answer");
    Require([Pressing(alert, @"\e") isEqual:@"Cancel"], @"Escape must cancel");
  }
  Clone(@"one");
  Clone(@"two");
  NSString *old = Build(app, @"one/atlas", 500), *new = Build(app, @"two/atlas", 50);
  NSString *identifier = [SRAppInfo infoWithPath:app].bundleIdentifier, *data = NSProcessInfo.processInfo.environment[@"SIMRUN_DATA"];
  for (NSString *path in @[ new, [old stringByAppendingPathComponent:@"Watch/Inner.app"], [data stringByAppendingPathComponent:@"Gone.app"] ]) {
    SRNoteBuild(@{@"app" : path, @"bundleID" : identifier, @"started" : [NSDate date]});
  }
  // what a server from before builds/ leaves
  NSString *runs = [data stringByAppendingPathComponent:@"older/runs"];
  [NSFileManager.defaultManager createDirectoryAtPath:runs withIntermediateDirectories:YES attributes:nil error:nil];
  [@{@"launchID" : @"x", @"app" : old, @"started" : [NSDate date], @"ended" : [NSDate date]} writeToFile:[runs stringByAppendingPathComponent:@"x.plist"] atomically:YES];
  [SRDefaults() setObject:@[ runs ] forKey:@"RunFolders"];
  [SREnvironment createContainerForIdentifier:identifier profile:nil];
  [SREnvironment createContainerForIdentifier:identifier profile:@"dark"];

  SampleWatch *watch = [SampleWatch new];
  watch.sample = [SRThings new];
  NSDictionary *mine = @{@"pid" : @(getpid()), @"launchID" : @"mine", @"title" : @"Mine", @"bundleID" : identifier, @"app" : old};
  [watch take:[SRLook now] apps:@[ mine, @{@"pid" : @(getpid()), @"launchID" : @"not", @"title" : @"Other", @"bundleID" : @"dev.other"} ] of:watch.sample];
  SRHub *hub = [[SRHub alloc] initWithWatch:watch];
  Load(hub);
  SRApp *found = [[hub valueForKey:@"apps"] appWithIdentifier:identifier];
  NSArray *paths = @[ new, old ], *places = @[ @"atlas, main (two/atlas)", @"atlas, main (one/atlas)" ];
  Require([[found.builds valueForKey:@"path"] isEqual:paths] && [[found.builds valueForKey:@"place"] isEqual:places], found.builds.description);
  Require([found.builds.firstObject.configuration isEqual:@"Debug"], @"Configuration");
  Require([[hub valueForKeyPath:@"sidebar.rows"] containsObject:@"app:dev.other"], @"An app that runs without a build has a page too");
  [[hub valueForKey:@"sidebar"] select:[@"app:" stringByAppendingString:identifier]];
  SRAppPage *page = [hub valueForKey:@"appPage"];
  while (!page.rows[@"Profiles"]) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    [hub refresh];
  }
  Require([[page.rows[@"Builds"] valueForKey:@"title"] isEqual:places], @"The page's builds");
  Require([[page.rows[@"Profiles"] valueForKey:@"title"] isEqual:@[ @"Default", @"dark" ]], @"The page's profiles");
  [[hub valueForKey:@"grid"] selectAll:nil];
  Require([[hub.selection valueForKey:@"identifier"] isEqual:@[ @"mine" ]], @"The page has the app's own runs, and nothing else can be selected");

  Questions(identifier);
  SRRun *run = [SRRun runOf:found.builds.firstObject];
  SRRunSheet *sheet = [[SRRunSheet alloc] initWithRun:run builds:found.builds];
  Require([Shown(sheet, @"_go") isEqual:@"Run"] && [[sheet valueForKey:@"_new"] isHidden], @"A free profile");
  Require(![[sheet valueForKey:@"window"] preventsApplicationTerminationWhenModal], @"Quit beeps while the sheet is open");
  [sheet setValue:@[ mine ] forKey:@"running"];
  [sheet update];
  Require([Shown(sheet, @"_go") isEqual:@"Open the Running One"] && ![[sheet valueForKey:@"_new"] isHidden], @"A profile in use");
  [[sheet valueForKey:@"start"] selectItemAtIndex:1];
  [sheet update];
  Require([Shown(sheet, @"_go") isEqual:@"Run"], @"Other data ends the run there");
  NSPopUpButton *profile = [sheet valueForKey:@"profile"];
  [profile selectItem:profile.lastItem];
  [[sheet valueForKey:@"name"] setStringValue:@"DARK"];
  [sheet changed:profile];
  Require(![[sheet valueForKey:@"_go"] isEnabled], @"A new profile with the name of another");
  [[sheet valueForKey:@"name"] setStringValue:@"light"];
  [sheet update];
  Require([[sheet valueForKey:@"_go"] isEnabled], @"A new profile");
  SRRunOptions *gone = [SRRunOptions new];
  gone.device = @"com.example.iPhone-1";
  run = [SRRun runOf:found.builds.firstObject];
  run.options = gone;
  sheet = [[SRRunSheet alloc] initWithRun:run builds:found.builds];
  Require(![[sheet valueForKey:@"_go"] isEnabled], @"A device that the system doesn't have");
  run = [SRRun runOf:found.builds.firstObject];
  run.replaces = @"mine";
  sheet = [[SRRunSheet alloc] initWithRun:run builds:found.builds];
  [sheet setValue:@[ mine ] forKey:@"running"];
  [sheet update];
  Require([Shown(sheet, @"_go") isEqual:@"Relaunch"], @"The run that is replaced doesn't hold its profile");
  SRRunChooser *chooser = [[SRRunChooser alloc] initWithApps:[hub valueForKey:@"apps"] choose:^(SRBuild *b, BOOL with) {
    Require(NO, @"A search without a match must run nothing");
  }];
  Require(![[chooser valueForKey:@"window"] preventsApplicationTerminationWhenModal], @"Quit beeps while the list is open");
  NSSearchField *search = [chooser valueForKey:@"search"];
  search.stringValue = @"no such app";
  [chooser controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:search]];
  Require([[chooser valueForKeyPath:@"none.stringValue"] isEqual:@"No matching build"] && [search.delegate control:search textView:[NSTextView new] doCommandBySelector:@selector(insertNewline:)],
          @"Return beeps where nothing matches");
  [watch take:[SRLook now] apps:@[] of:watch.sample];
  [[hub valueForKey:@"sidebar"] select:@"All Runs"];
  [[hub valueForKey:@"apps"] setValue:@YES forKey:@"noRuntime"];
  [hub refresh];
  Require([[hub valueForKeyPath:@"emptyTitle.stringValue"] isEqual:@"No iOS Simulator runtime"] && [[hub valueForKeyPath:@"start.title"] isEqual:@"Open Xcode"], @"Without an iOS runtime");
  Require(!hub.window.visible, @"The check must stay offscreen");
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
  Load(hub);
  SRHistory *history = [hub valueForKey:@"history"];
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
  Load(hub);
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
    if ([what isEqual:@"app"] && argc > 2) {
      [NSApplication sharedApplication];
      [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
      Options();
      Deleted();
      AppPage(@(argv[2]));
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
