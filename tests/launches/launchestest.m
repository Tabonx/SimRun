// launchestest.m — where a run stands and who has which profile (SRLaunches in server/launches.m), without an app or a server.
#import "server/server.h"

static int failures;
static void Expect(BOOL ok, NSString *what) {
  if (!ok) {
    fprintf(stderr, "FAIL %s\n", what.UTF8String);
    failures++;
  }
}

@interface Process : NSObject
@property pid_t pid;
@property BOOL terminated, windowOpen;
@property NSDate *lastInput;
@end
@implementation Process
- (void)terminate {
  _terminated = YES;
}
@end

typedef NS_ENUM(NSInteger, Kind) { Detached, Attached, WithData };
static const SRRunState kLast = SRRunRefused;

static SRRequest *Run(Kind kind, NSString *profile) {
  static SRClient *client;
  client = client ?: [[SRClient alloc] initForPerson:^(NSDictionary *reply) {}];
  SRRequest *r = [SRRequest new];
  r.appPath = @"/x/Notes.app";
  r.title = @"Notes";
  r.identifier = @"dev.test.notes";
  r.profile = profile;
  r.client = kind == Attached ? client : nil;
  r.data = kind == WithData ? @{ @"name": @"saved" } : nil;
  return r;
}
static BOOL Move(SRLaunches *runs, SRRequest *r, SRRunState state) {
  if (state == SRRunRunning) {
    r.session = (id)[Process new];
  } else if (state == SRRunEnded) {
    [r didExit:0];
  } else if (state == SRRunStarting) {
    r.data = nil;   // it has it
  }
  return [runs move:r to:state];
}
static NSArray<NSNumber *> *WayTo(SRRunState state) {
  return @{ @(SRRunNew): @[], @(SRRunWaiting): @[ @(SRRunWaiting) ], @(SRRunStarting): @[ @(SRRunWaiting), @(SRRunStarting) ],
            @(SRRunRunning): @[ @(SRRunWaiting), @(SRRunStarting), @(SRRunRunning) ],
            @(SRRunUsable): @[ @(SRRunWaiting), @(SRRunStarting), @(SRRunRunning), @(SRRunUsable) ],
            @(SRRunEnded): @[ @(SRRunWaiting), @(SRRunStarting), @(SRRunRunning), @(SRRunEnded) ],
            @(SRRunGivenUp): @[ @(SRRunWaiting), @(SRRunGivenUp) ], @(SRRunRefused): @[ @(SRRunRefused) ] }[@(state)];
}
static SRRequest *Bring(SRLaunches *runs, SRRequest *r, SRRunState state) {
  for (NSNumber *next in WayTo(state)) {
    Expect(Move(runs, r, next.integerValue), [NSString stringWithFormat:@"no way to state %@", next]);
  }
  return r;
}

static void TestTransitions(void) {
  NSDictionary<NSNumber *, NSArray *> *legal = @{
    @(SRRunNew): @[ @(SRRunWaiting), @(SRRunRefused) ],
    @(SRRunWaiting): @[ @(SRRunStarting), @(SRRunGivenUp) ],
    @(SRRunStarting): @[ @(SRRunRunning), @(SRRunGivenUp) ],
    @(SRRunRunning): @[ @(SRRunUsable), @(SRRunEnded) ],
    @(SRRunUsable): @[ @(SRRunEnded) ],
    @(SRRunGivenUp): @[ @(SRRunRefused) ],
  };
  for (SRRunState from = SRRunNew; from <= kLast; from++) {
    for (SRRunState to = SRRunNew; to <= kLast; to++) {
      SRLaunches *runs = [SRLaunches new];
      SRRequest *r = Bring(runs, Run(Detached, nil), from);
      __block int told = 0;
      r.onMove = ^(SRRequest *moved) {
        told++;
      };
      BOOL may = [legal[@(from)] containsObject:@(to)];
      BOOL moved = [runs move:r to:to];
      Expect(moved == may && r.state == (may ? to : from) && told == may, [NSString stringWithFormat:@"from %ld to %ld", (long)from, (long)to]);
    }
  }
}

static void TestAnswers(void) {
  for (NSNumber *end in @[ @(SRRunUsable), @(SRRunEnded), @(SRRunRefused) ]) {
    SRLaunches *runs = [SRLaunches new];
    SRRequest *r = Run(Detached, nil);
    NSMutableArray *told = [NSMutableArray array];
    r.onMove = ^(SRRequest *moved) {
      [told addObject:@(moved.state)];
    };
    __block int exits = 0;
    [r afterExit:^{
      exits++;
    }];
    Bring(runs, r, end.integerValue);
    Expect([told.lastObject isEqual:end] && !r.onMove, [NSString stringWithFormat:@"whoever launched it is told %@", told]);
    if (r.running) {
      Move(runs, r, SRRunEnded);
      Expect([told.lastObject isEqual:end], @"whoever has a usable app hears of its end as if it hadn't become so");
    }
    Expect(exits == (r.state == SRRunEnded), @"what waits for its exit");
    if (r.state == SRRunEnded) {
      [r afterExit:^{
        exits++;
      }];
      Expect(exits == 2, @"what asks for its exit later waits for good");
    }
  }

  SRLaunches *runs = [SRLaunches new];
  for (NSNumber *state in @[ @(SRRunWaiting), @(SRRunStarting) ]) {
    SRRequest *r = Bring(runs, Run(Attached, nil), state.integerValue);
    [runs giveUp:r because:nil];
    Expect(r.state == state.integerValue, @"given up for nothing");
    [runs giveUp:r because:@"first"];
    [runs giveUp:r because:@"second"];
    Expect(r.state == SRRunGivenUp && [r.problem isEqual:@"first"] && !Move(runs, r, SRRunStarting) && !Move(runs, r, SRRunRunning), @"a run that was given up starts");
  }
  SRRequest *r = Bring(runs, Run(Attached, nil), SRRunRunning);
  [runs giveUp:r because:@"gone"];
  Expect(r.running && r.session.terminated && !r.problem, @"an app that is given up isn't asked to quit");
}

static void TestProfiles(void) {
  for (SRRunState state = SRRunWaiting; state <= kLast; state++) {
    for (NSNumber *kind in @[ @(Detached), @(Attached), @(WithData) ]) {
      SRLaunches *runs = [SRLaunches new];
      SRRequest *first = Bring(runs, Run(kind.integerValue, @"dark"), state);
      BOOL runsNow = state == SRRunRunning || state == SRRunUsable, over = state == SRRunEnded || state == SRRunRefused, has = !over && state != SRRunGivenUp;
      BOOL replaces = first.data && state == SRRunWaiting;
      NSString *what = [NSString stringWithFormat:@"with a run of kind %@ in state %ld", kind, (long)state];
      Expect(runs.busy == !over && [runs isUsed:@"dark" of:@"dev.test.notes"] == !over, [what stringByAppendingString:@" the server or the profile may go"]);
      Expect(![runs isUsed:nil of:@"dev.test.notes"] && ![runs isUsed:@"dark" of:@"dev.test.other"], [what stringByAppendingString:@" another profile or app is used"]);
      Expect([runs.running containsObject:first] == runsNow && [runs.ended containsObject:first] == (state == SRRunEnded), [what stringByAppendingString:@" it is in the wrong list"]);
      Expect([runs hold:Run(Detached, @"dark")] == (has ? first : nil), [what stringByAppendingString:@" another one"]);
      runs = [SRLaunches new];
      first = Bring(runs, Run(kind.integerValue, @"dark"), state);
      Expect([runs hold:Run(Attached, @"dark")] == (has && replaces ? first : nil), [what stringByAppendingString:@" one beside it"]);
      Expect(![runs hold:Run(WithData, nil)], [what stringByAppendingString:@" one in another profile"]);
      runs = [SRLaunches new];
      first = Bring(runs, Run(kind.integerValue, @"dark"), state);
      SRClaim *restore = [SRClaim new];
      restore.identifier = first.identifier;
      restore.profile = @"dark";
      restore.data = @{ @"name": @"saved" };
      Expect([runs hold:restore] == (has && !runsNow ? first : nil), [what stringByAppendingString:@" a restore"]);
      Expect([[runs endingFor:restore] isEqual:runsNow ? @[ first ] : @[]], [what stringByAppendingString:@" what ends for a restore"]);
    }
  }

  SRLaunches *runs = [SRLaunches new];
  SRClaim *restore = [SRClaim new];
  restore.identifier = @"dev.test.notes";
  restore.data = @{ @"name": @"saved" };
  [runs hold:restore];
  Expect(runs.busy && [runs isUsed:nil of:@"dev.test.notes"] && [runs hold:Run(Attached, nil)] == restore, @"a profile isn't its own while a state is restored");
  [runs letGo:restore];
  Expect(!runs.busy && ![runs hold:Run(Detached, nil)], @"a restore keeps the profile");
}

static void TestWhatEnds(void) {
  SRLaunches *runs = [SRLaunches new];
  SRRequest *old = Bring(runs, Run(Detached, nil), SRRunUsable), *beside = Bring(runs, Run(Attached, nil), SRRunRunning);
  SRRequest *data = Run(WithData, nil);
  data.ends = @[];
  Expect([runs hold:data] == old, @"data is replaced under a run that may not end for it");
  data.ends = @[ old.launchID ];
  Expect([runs hold:data] == beside, @"data is replaced under one that wasn't agreed to");
  data.ends = nil;
  Expect(![runs hold:data] && [[runs endingFor:data] isEqual:@[ old, beside ]], @"new data doesn't end all runs in the profile");
  [runs giveUp:data because:@"gone"];
  Expect(![runs endingFor:data].count, @"a run that was given up ends others");

  SRRequest *again = Run(Attached, @"other");
  again.replaces = old;
  Expect(![runs hold:again] && [[runs endingFor:again] isEqual:@[ old ]], @"a run doesn't replace the one it starts again");
  SRRequest *twice = Run(Attached, @"third");
  twice.replaces = old;
  Expect([runs hold:twice] == again, @"two runs replace the same one");

  runs = [SRLaunches new];
  old = Bring(runs, Run(Detached, nil), SRRunUsable);
  [old.session terminate];
  Expect(![runs endingFor:Run(Attached, nil)].count, @"a run beside the one that quits waits for it");
  SRRequest *next = Run(Detached, nil);
  Expect(![runs hold:next] && [[runs endingFor:next] isEqual:@[ old ]], @"a run doesn't wait for the one that quits in its profile");
}

static void TestEnded(void) {
  SRLaunches *runs = [SRLaunches new];
  SRRequest *first = Bring(runs, Run(Attached, nil), SRRunRunning), *second = Bring(runs, Run(Attached, nil), SRRunRunning);
  Move(runs, first, SRRunUsable);
  Expect([runs.running isEqual:@[ first, second ]], @"the running ones aren't in the order they started");
  Process *window = (id)second.session;
  window.windowOpen = YES;
  Move(runs, second, SRRunEnded);
  Move(runs, first, SRRunEnded);
  Expect([runs.ended isEqual:@[ second, first ]], @"the ended ones aren't in the order they ended");
  for (int i = 0; i < 100; i++) {
    Bring(runs, Run(Attached, nil), SRRunEnded);
  }
  Expect(runs.ended.count == 100 && runs.ended[0] == second && ![runs.ended containsObject:first], @"not the oldest without a window went");
}

// Runs that come, go on, quit and are given up in any order, as the server moves them.
static void TestAnyOrder(void) {
  srandom(1);
  SRLaunches *runs = [SRLaunches new];
  NSMutableSet<NSString *> *detached = [NSMutableSet set], *withData = [NSMutableSet set];
  int started = 0, refused = 0;
  for (int i = 0; i < 5000; i++) {
    SRRequest *r = runs.unfinished.count ? runs.unfinished[(NSUInteger)random() % runs.unfinished.count] : nil;
    switch (random() % 8) {
      case 0: {
        Kind kind = random() % 3;
        SRRequest *new = Run(kind, random() % 2 ? @"dark" : nil);
        new.replaces = kind == Detached && random() % 4 == 0 ? runs.running.firstObject : nil;
        if (![runs hold:new]) {
          [kind == WithData ? withData : kind == Detached ? detached : nil addObject:new.launchID];
          for (SRRequest *other in [runs endingFor:new]) {
            [other.session terminate];
          }
        }
        break;
      }
      case 1:
        if (r.state != SRRunGivenUp) {
          [runs giveUp:r because:@"gone"];
          refused++;
        }
        break;
      default:
        if (r.state == SRRunGivenUp) {
          Move(runs, r, SRRunRefused);
        } else if (r.running) {
          Move(runs, r, r.session.terminated || random() % 3 == 0 || r.state == SRRunUsable ? SRRunEnded : SRRunUsable);
        } else if (r.state == SRRunStarting) {
          Move(runs, r, SRRunRunning);
        } else if (r && ![runs endingFor:r].count) {
          Move(runs, r, SRRunStarting);
          started++;
          for (SRRequest *other in runs.unfinished) {
            BOOL there = other != r && [other isIn:r.profile of:r.identifier] && (other.running || other.state == SRRunStarting);
            Expect(!there || ![withData containsObject:r.launchID], [NSString stringWithFormat:@"step %d: data is replaced under a run", i]);
            BOOL alone = [detached containsObject:r.launchID] && ([detached containsObject:other.launchID] || [withData containsObject:other.launchID]);
            Expect(!there || !alone || other.session.terminated, [NSString stringWithFormat:@"step %d: two runs in one profile", i]);
          }
        }
    }
  }
  Expect(started > 300 && refused > 100, @"too little happened");
}

int main(void) {
  @autoreleasepool {
    TestTransitions();
    TestAnswers();
    TestProfiles();
    TestWhatEnds();
    TestEnded();
    TestAnyOrder();
  }
  return failures ? 1 : 0;
}
