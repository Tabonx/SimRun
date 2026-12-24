// hubtest.m — the hub (docs/hub.md) without showing a window: `draw` renders it with made-up things into pictures, `watch`
// follows real ones, prints what happens and presses the buttons that stdin names. It sees only the SimRun at -socket and the
// simulators whose names start with -simulators, so it can't touch what isn't the test's; with -all YES it presses nothing.
#import <Cocoa/Cocoa.h>
#include <sys/resource.h>
#import "hub.h"
#import "card.h"

static double CPU(void) {
  struct rusage r;
  getrusage(RUSAGE_SELF, &r);
  return r.ru_utime.tv_sec + r.ru_utime.tv_usec / 1e6 + r.ru_stime.tv_sec + r.ru_stime.tv_usec / 1e6;
}
static void Wait(double seconds) {
  [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

// ---------------------------------------------------------------- pictures
@interface FakeWatch : SRWatch
@property NSArray<SRThings *> *fakes;
@property BOOL notReady;
@end
@implementation FakeWatch
- (NSArray<SRThings *> *)groups {
  return self.fakes ?: @[];
}
- (BOOL)ready {
  return !self.notReady;
}
@end

static CGImageRef Screen(size_t w, size_t h, double hue) {   // something like an app
  CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, colors, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
  CGContextSetGrayFillColor(c, hue < 0.5 ? 1 : 0.08, 1);
  CGContextFillRect(c, CGRectMake(0, 0, w, h));
  for (int i = 0; i < 6; i++) {
    CGContextSetFillColorWithColor(c, [NSColor colorWithHue:hue saturation:0.6 brightness:0.9 alpha:i ? 0.35 : 1].CGColor);
    CGContextFillRect(c, CGRectMake(w * 0.07, h * (0.72 - i * 0.13), w * 0.86, h * (i ? 0.1 : 0.2)));
  }
  CGImageRef image = CGBitmapContextCreateImage(c);
  CGContextRelease(c);
  CGColorSpaceRelease(colors);
  return image;
}
static SRThing *Thing(BOOL simulator, NSDictionary *info, NSDictionary *more, CGSize screen) {
  static int made;
  SRThing *t = [SRThing new];
  [t setValue:[NSString stringWithFormat:@"fake-%d", ++made] forKey:@"identifier"];
  [t setValue:@(simulator) forKey:@"simulator"];
  [t setValue:info forKey:@"info"];
  [t setValue:@(SRThingRunning) forKey:@"state"];
  [t setValue:@"claude" forKey:@"user"];
  [t setValue:@(made * 37 % 400 * 1048576ull + 60000000) forKey:@"memory"];
  [t setValuesForKeysWithDictionary:more ?: @{}];
  if (screen.width) {
    CGImageRef (*make)(size_t, size_t, double) = Screen;
    [t performSelector:@selector(setPicture:) withObject:(__bridge id)make(screen.width, screen.height, made * 0.23 - floor(made * 0.23))];
  }
  return t;
}
static SRThing *App(NSString *title, NSString *device, double started, double unused, NSDictionary *more, CGSize screen) {
  return Thing(NO, @{ @"title": title, @"device": device, @"runtime": @"iOS 27.2 (24B8117)", @"headless": @YES, @"attached": @NO, @"cwd": @"/", @"profile": @"list-dark",
                      @"started": [NSDate dateWithTimeIntervalSinceNow:-started], @"lastUsed": [NSDate dateWithTimeIntervalSinceNow:-unused] }, more, screen);
}
static SRThing *Simulator(NSString *name, NSArray *apps, double started, NSDictionary *more, CGSize screen) {
  return Thing(YES, @{ @"name": name, @"udid": NSUUID.UUID.UUIDString, @"runtime": @"iOS 27.2", @"apps": apps,
                       @"started": [NSDate dateWithTimeIntervalSinceNow:-started] }, more, screen);
}
static SRThings *Group(NSString *place, NSArray *things, NSDictionary *more) {
  static int made;
  SRThings *g = [SRThings new];
  [g setValue:place ? [NSString stringWithFormat:@"server-%d", ++made] : @"simulators" forKey:@"identifier"];
  [g setValue:place ? @{ @"pid": @1, @"socket": @"/nowhere", @"place": place } : nil forKey:@"server"];
  [g setValue:[things mutableCopy] forKey:@"things"];
  [g setValue:@(487 * 1048576ull) forKey:@"memory"];
  [g setValuesForKeysWithDictionary:more ?: @{}];
  return g;
}

static void Draw(SRHub *hub, NSString *file, NSSize size) {
  NSWindow *w = hub.window;
  for (NSString *look in @[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]) {
    w.appearance = [NSAppearance appearanceNamed:look];
    [w setContentSize:size];
    [hub refresh];
    [w layoutIfNeeded];
    Wait(0.3);
    [hub refresh];
    [w displayIfNeeded];
    NSView *all = w.contentView.superview;
    NSBitmapImageRep *rep = [all bitmapImageRepForCachingDisplayInRect:all.bounds];
    [w.appearance performAsCurrentDrawingAppearance:^{
      [all cacheDisplayInRect:all.bounds toBitmapImageRep:rep];
    }];
    NSString *path = [file stringByAppendingString:look == NSAppearanceNameAqua ? @"-light.png" : @"-dark.png"];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:NO];
    printf("%s\n", path.UTF8String);
  }
}

static int DrawAll(NSString *dir) {
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  FakeWatch *watch = [FakeWatch new];
  SRHub *hub = [[SRHub alloc] initWithWatch:watch];
  NSString *here = NSFileManager.defaultManager.currentDirectoryPath;
  CGSize phone = { 294, 640 }, pad = { 445, 640 }, padWide = { 640, 445 }, clock = { 208, 248 };
  NSString *(^path)(NSString *) = ^(NSString *name) {
    return [dir stringByAppendingPathComponent:name];
  };
  NSSize normal = { 980, 720 }, small = { 257, 560 }, large = { 1600, 1000 };
  Draw(hub, path(@"0"), normal);
  Draw(hub, path(@"0-small"), small);
  watch.fakes = @[ Group(here, @[ App(@"Epoch", @"iPad Air 11-inch (M3)", 11, 2, nil, pad) ], nil) ];
  Draw(hub, path(@"1"), normal);
  Draw(hub, path(@"1-small"), small);
  NSArray *simulators = @[
    Simulator(@"iPhone 18 Pro", @[ @"Epoch" ], 7300, @{ @"usedNow": @YES, @"seenUsed": NSDate.date, @"userFolder": here, @"memory": @(2100 * 1048576ull) }, phone),
    Simulator(@"simrun-input iPad", @[], 9000, @{ @"user": NSNull.null, @"memory": @(1900 * 1048576ull) }, padWide) ];
  [simulators[1] setValue:nil forKey:@"user"];
  watch.fakes = @[ Group(nil, simulators, @{ @"memory": @(4000 * 1048576ull) }), Group(here, @[ App(@"WatchTest", @"Apple Watch Series 11 (46mm)", 4000, 1500, nil, clock) ], nil) ];
  Draw(hub, path(@"3"), normal);
  Draw(hub, path(@"3-small"), small);
  Draw(hub, path(@"3-large"), large);

  // everything that can be the matter, with names that are too long
  SRThing *long_ = App(@"An App Whose Name Is Much Longer Than Its Card", @"iPad Pro 13-inch (M5) (16GB)", 200000, 90000,
                       @{ @"userFolder": [here stringByAppendingPathComponent:@"src"] }, padWide);
  SRThing *asked = App(@"Epoch", @"iPhone 18 Pro", 60, 3, @{ @"state": @(SRThingStopping), @"stopSince": NSDate.date }, phone);
  SRThing *stuck = App(@"Epoch", @"iPhone 18 Pro", 60, 3, @{ @"state": @(SRThingStopping), @"stopSince": NSDate.distantPast }, phone);
  SRThing *ended = App(@"Epoch", @"iPhone 18 Pro", 60, 3, @{ @"state": @(SRThingEnded), @"endedAt": NSDate.date }, phone);
  SRThing *wrong = App(@"Epoch", @"iPhone 18 Pro", 60, 3, @{ @"problem": @"Epoch hasn't shown anything yet, so there is nothing to open" }, CGSizeZero);
  SRThing *booting = Simulator(@"simrun-new", @[], 2, @{ @"state": @(SRThingBooting) }, CGSizeZero);
  watch.fakes = @[ Group(nil, @[ booting ], nil), Group(here, @[ long_, asked, stuck, ended, wrong ], nil),
                   Group(@"/usr/local/some/where/very/deep/SimRun.app", @[ App(@"Hello", @"iPhone 18 Pro", 60, 700, nil, phone) ], @{ @"answers": @NO }),
                   Group(@"/tmp", @[], @{ @"stopping": @YES, @"stopSince": NSDate.date }) ];
  Draw(hub, path(@"trouble"), NSMakeSize(1240, 1620));
  Draw(hub, path(@"trouble-small"), small);
  NSMutableArray *many = [NSMutableArray array];
  for (int i = 0; i < 20; i++) {
    [many addObject:App(@[ @"Epoch", @"SUI", @"Hello", @"MellowNotify" ][i % 4], @[ @"iPhone 18 Pro", @"iPad Air 11-inch (M3)", @"Apple Watch Ultra 3" ][i % 3], 60 * i, 55 * i, nil,
                        i % 3 == 0 ? phone : i % 3 == 1 ? pad : clock)];
  }
  watch.fakes = @[ Group(here, many, nil) ];
  Draw(hub, path(@"20"), normal);
  Draw(hub, path(@"20-large"), large);
  hub.search = @"no such thing";
  Draw(hub, path(@"search"), normal);
  return 0;
}

// ---------------------------------------------------------------- real things
static NSString *Line(SRThings *g, SRThing *t) {
  NSString *state = @[ @"booting", @"running", @"stopping", @"ended" ][t.state];
  return [NSString stringWithFormat:@"%@ %@ %@ pid=%d%@%@%@%@", t.simulator ? t.info[@"name"] : t.info[@"title"], t.identifier, state, t.pid, t.picture ? @" picture" : @"",
                                    t.overdue ? @" overdue" : @"", g.answers ? @"" : @" no-answer", t.problem ? [@" problem: " stringByAppendingString:t.problem] : @""];
}

// Prints a line whenever something changes, does what comes on stdin (stop-unused | stop-server | force-server, or stop | force with a name or
// identifier: of what -socket and -simulators let it see) and ends with it.
static int Watch(SRWatch *watch, BOOL mayPress, NSString *file) {
  NSDate *begun = [NSDate date];
  __block NSSet *said = [NSSet set];
  SRHub *hub = file ? [[SRHub alloc] initWithWatch:watch] : nil;
  dispatch_block_t draw = watch.onChange;
  dispatch_block_t say = ^{
    NSMutableSet *lines = [NSMutableSet set];
    for (SRThings *g in watch.groups) {
      if (g.server) {
        [lines addObject:[NSString stringWithFormat:@"server %@%@%@", g.server[@"pid"], g.answers ? @"" : @" no-answer", g.overdue ? @" overdue" : g.stopping ? @" stopping" : @""]];
      }
      for (SRThing *t in g.all) {
        [lines addObject:Line(g, t)];
      }
    }
    for (NSString *l in [lines.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
      if (![said containsObject:l]) {
        printf("%.2f + %s\n", -begun.timeIntervalSinceNow, l.UTF8String);
      }
    }
    for (NSString *l in [said.allObjects sortedArrayUsingSelector:@selector(compare:)]) {
      if (![lines containsObject:l]) {
        printf("%.2f - %s\n", -begun.timeIntervalSinceNow, l.UTF8String);
      }
    }
    fflush(stdout);
    said = lines;
  };
  watch.onChange = ^{
    if (draw) {
      draw();
    }
    say();
  };
  watch.watching = YES;
  __block BOOL over = NO;
  dispatch_async(dispatch_get_global_queue(0, 0), ^{
    char line[1000];
    while (fgets(line, sizeof line, stdin)) {
      NSArray<NSString *> *words = [[@(line) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@" "];
      dispatch_sync(dispatch_get_main_queue(), ^{
        if (mayPress && [words[0] isEqual:@"stop-unused"]) {
          [watch stopLeftBehind:watch.leftBehind];
        }
        for (SRThings *g in mayPress ? watch.groups : @[]) {
          if ([words[0] isEqual:@"stop-server"] && g.server) {
            [watch stopServer:g];
          } else if ([words[0] isEqual:@"force-server"] && g.server) {
            [watch forceServer:g];
          }
          for (SRThing *t in g.all) {
            if (words.count > 1 && [@[ t.identifier, t.info[@"title"] ?: t.info[@"name"] ] containsObject:words[1]]) {
              if ([words[0] isEqual:@"stop"]) {
                [watch stop:t];
              } else if ([words[0] isEqual:@"force"]) {
                [watch force:t];
              }
            }
          }
        }
        printf("%.2f did %s\n", -begun.timeIntervalSinceNow, [words componentsJoinedByString:@" "].UTF8String);
        fflush(stdout);
      });
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      over = YES;
    });
  });
  Wait(5);
  double cpu = CPU();
  NSDate *from = [NSDate date];
  while (!over) {
    Wait(0.1);
  }
  printf("CPU %.2f %% over %.0f s\n", (CPU() - cpu) / -from.timeIntervalSinceNow * 100, -from.timeIntervalSinceNow);
  if (hub) {
    Draw(hub, file, NSMakeSize(980, 720));
  }
  return 0;
}

int main(int argc, char **argv) {
  @autoreleasepool {
    [NSApplication sharedApplication].activationPolicy = NSApplicationActivationPolicyProhibited;
    NSString *what = argc > 1 ? @(argv[1]) : @"";
    if ([what isEqual:@"draw"] && argc > 2) {
      return DrawAll(@(argv[2]));
    }
    NSUserDefaults *options = NSUserDefaults.standardUserDefaults;   // -socket <path> -simulators <prefix> -draw <file> -all YES -unused <seconds>
    NSString *socket = [options stringForKey:@"socket"], *prefix = [options stringForKey:@"simulators"], *file = [options stringForKey:@"draw"];
    BOOL all = [options boolForKey:@"all"];
    kSRLeftBehind = [options doubleForKey:@"unused"] ?: kSRLeftBehind;
    SRWatch *watch = [SRWatch new];
    watch.sees = ^BOOL(NSDictionary *found) {
      return all || (found[@"socket"] ? [found[@"socket"] isEqual:socket] : prefix && [found[@"name"] hasPrefix:prefix]);
    };
    if ([what isEqual:@"watch"]) {
      return Watch(watch, !all, file);
    }
    fprintf(stderr, "usage: hubtest draw <dir> | watch [-socket <path>] [-simulators <prefix>] [-all YES] [-unused <seconds>] [-draw <file>]\n");
    return 2;
  }
}
