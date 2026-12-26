// The overview without a window. Only sees the check's socket or its simulator.
#import "history.h"
#import "presentation.h"
#import "running/running.h"

@interface SRWatch (Check)
- (void)take:(SRLook *)look apps:(NSArray *)apps of:(SRThings *)group;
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
    Require(SRCanQuit(@[ t ]) && !SRCanQuit(@[ t, legacy ]), @"Quit is for the whole selection");
    Require([SRQuitLabel(@[ t, legacy ]) isEqual:@"Quit…"], @"An unknown owner also needs a question");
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

static void History(void) {
  SRHistory *history = [SRHistory new];
  __block BOOL done = NO;
  history.onChange = ^{
    done = YES;
  };
  [history update:@[]];
  while (!done) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
  }
  Require(history.ended.count == 50, @"Keep only 50 ended runs");
  Require([history.ended.firstObject.identifier isEqual:@"run3"], @"Newest 50 first, then crashes first");
  Require([history.ended[1].identifier isEqual:@"run52"], @"Newest non-crash");
  Require([history.ended.lastObject.identifier isEqual:@"run4"], @"Oldest non-crash");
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
          NSDictionary *reply = SRAskServer(socket, @{@"action" : @"quit",
                                                      @"instance" : t.instance,
                                                      @"ifUnused" : @900},
                                            3);
          Require([reply[@"code"] isEqual:@"in_use"], @"Server must enforce the idle time at quit");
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
      History();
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
