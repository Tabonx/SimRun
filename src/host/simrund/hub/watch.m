// watch.m — see watch.h.
#import "watch.h"
#import <ImageIO/ImageIO.h>
#include <notify.h>
#import "running/running.h"
#import "simdevice.h"
#include "simrund_proto.h"

NSTimeInterval kSRLeftBehind = 15 * 60;
static const NSTimeInterval kEvery = 1, kDetailsEvery = 5, kPictureEvery = 2, kInUse = 60, kEndedStays = 8;
// SimRun kills an app that hasn't quit after 5 s; a simulator takes 3 s, and more on a busy Mac
static const NSTimeInterval kQuitTakes = 8, kShutdownTakes = 25, kPictureTakes = 5;
static const size_t kPictureHeight = 640;

static NSTimeInterval Since(NSDate *date) {
  return date ? -date.timeIntervalSinceNow : INFINITY;
}

@interface SRThing () {
 @public
  SRSimDevice *_device;   // used by one picture at a time
}
@property NSString *identifier;
@property BOOL simulator;
@property pid_t pid;
@property NSDate *started;          // of the process, so that no other one with its pid is ever killed
@property NSDictionary *info;
@property uint64_t memory;
@property SRThingState state;
@property BOOL usedNow, mayHaveWindow;
@property NSDate *stopSince, *endedAt, *seenUsed, *pictureAt, *pictureSince;   // pictureSince: one is being taken
@property NSNumber *drawn;
@property NSString *problem, *pictureProblem, *user, *userFolder;
@end
@implementation SRThing
- (void)dealloc {
  CGImageRelease(_picture);
}
- (void)setPicture:(CGImageRef)picture {   // takes it over
  CGImageRelease(_picture);
  _picture = picture;
}
- (NSString *)noPicture {
  if (_picture) {
    return nil;
  }
  if (_state == SRThingBooting) {
    return @"Starting up";
  }
  return self.pictureProblem ?: Since(self.pictureSince) > kPictureTakes && self.pictureSince ? @"It doesn't show its screen" : @"No picture yet";
}
- (BOOL)overdue {
  return _state == SRThingStopping && Since(_stopSince) > (_simulator ? kShutdownTakes : kQuitTakes);
}
- (NSString *)instance {
  return _info[@"launchID"] ?: @(_pid).description;   // a SimRun from before it had these
}
- (NSTimeInterval)unused {
  if (!_simulator) {
    return [_info[@"attached"] boolValue] || (!_info[@"launchID"] && !_info[@"headless"]) ? 0 : MAX(Since(_info[@"lastUsed"]), 0);
  }
  NSDate *last = _info[@"started"];
  for (NSDate *d in @[ _info[@"appStarted"] ?: last, _seenUsed ?: last ]) {
    last = [last laterDate:d];
  }
  return MAX(Since(last), 0);
}
- (BOOL)inUse {
  return self.unused < kInUse;
}
- (BOOL)leftBehind {
  // a SimRun from before `attached` can't say whether someone waits for the app
  BOOL sure = _simulator ? !_mayHaveWindow && !_usedNow : _info[@"attached"] && ![_info[@"watched"] boolValue];
  return sure && _state == SRThingRunning && self.unused >= kSRLeftBehind;
}
@end

@interface SRThings ()
@property NSString *identifier;
@property NSDictionary *server;
@property NSMutableArray<SRThing *> *things;
@property uint64_t memory;
@property BOOL answers, answered, asking, askAgain, stopping;
@property NSDate *askedAt, *stopSince, *started;
@property NSMutableArray<dispatch_block_t> *afterAnswer;
@end
@implementation SRThings
- (instancetype)init {
  if ((self = [super init])) {
    _things = [NSMutableArray array];
    _afterAnswer = [NSMutableArray array];
    _answers = YES;
  }
  return self;
}
- (NSArray<SRThing *> *)all {
  return [_things copy];
}
- (BOOL)overdue {
  return _stopping && Since(_stopSince) > kQuitTakes;
}
@end

@implementation SRWatch {
  dispatch_queue_t _queue;   // where the processes are looked at
  NSTimer *_timer;
  int _token;                // notify(3)
  NSMutableArray<SRThings *> *_servers;
  SRThings *_simulators;
  NSMutableArray<dispatch_block_t> *_afterLook;
  BOOL _looking, _lookAgain, _detailsNow, _looked;
  NSDate *_detailsAt;
  int _made;                 // identifiers
}
- (instancetype)init {
  if ((self = [super init])) {
    _queue = dispatch_queue_create("dev.simrun.hub", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    _servers = [NSMutableArray array];
    _afterLook = [NSMutableArray array];
    _simulators = [SRThings new];
    _simulators.identifier = @"simulators";
    _token = NOTIFY_TOKEN_INVALID;
  }
  return self;
}
- (void)dealloc {
  self.watching = NO;
}

- (void)setWatching:(BOOL)watching {
  if (watching == _watching) {
    return;
  }
  _watching = watching;
  [_timer invalidate];
  _timer = nil;
  if (_token != NOTIFY_TOKEN_INVALID) {
    notify_cancel(_token);
    _token = NOTIFY_TOKEN_INVALID;
  }
  if (!watching) {
    return;
  }
  __weak SRWatch *weakSelf = self;
  _timer = [NSTimer scheduledTimerWithTimeInterval:kEvery repeats:YES block:^(NSTimer *t) {
    [weakSelf beat];
  }];
  _timer.tolerance = kEvery / 10;
  notify_register_dispatch(SIMRUND_CHANGED, &_token, dispatch_get_main_queue(), ^(int token) {
    [weakSelf askAll];
  });
  _detailsNow = YES;
  [self look];
  [self askAll];
}

- (NSArray<SRThings *> *)groups {
  NSArray *servers = [_servers sortedArrayUsingComparator:^NSComparisonResult(SRThings *a, SRThings *b) {
    return [a.started compare:b.started];
  }];
  return _simulators.things.count ? [@[ _simulators ] arrayByAddingObjectsFromArray:servers] : servers;
}
- (NSArray<SRThing *> *)leftBehind {
  NSMutableArray *found = [NSMutableArray array];
  for (SRThings *g in self.groups) {
    for (SRThing *t in g.things) {
      if (t.leftBehind) {
        [found addObject:t];
      }
    }
  }
  return found;
}
- (BOOL)ready {
  for (SRThings *s in _servers) {
    if (!s.answered) {
      return NO;
    }
  }
  return _looked;
}
- (SRThings *)groupOf:(SRThing *)thing {
  for (SRThings *g in self.groups) {
    if ([g.things containsObject:thing]) {
      return g;
    }
  }
  return nil;
}
- (void)changed {
  if (self.onChange) {
    self.onChange();
  }
}

// ---------------------------------------------------------------- looking
- (void)beat {
  [self look];
  for (SRThings *s in _servers) {
    if (Since(s.askedAt) >= kDetailsEvery) {
      [self ask:s];
    }
  }
  [self takePictures];
}
- (void)look {
  [self lookThen:nil];
}
// `block` runs once a look that began after this call has been taken in.
- (void)lookThen:(dispatch_block_t)block {
  if (block) {
    [_afterLook addObject:[block copy]];
  }
  if (_looking) {
    _lookAgain = YES;
    return;
  }
  _looking = YES;
  NSArray<dispatch_block_t> *after = [_afterLook copy];
  [_afterLook removeAllObjects];
  BOOL details = _detailsNow || Since(_detailsAt) >= kDetailsEvery;
  _detailsNow = NO;
  NSSet *known = [NSSet setWithArray:[_simulators.things valueForKey:@"pid"]];
  dispatch_async(_queue, ^{
    SRLook *look = [SRLook now];
    NSMutableDictionary *more = [NSMutableDictionary dictionary];
    for (NSDictionary *s in look.simulators) {
      if ((details || ![known containsObject:s[@"pid"]]) && (!self.sees || self.sees(s))) {
        more[s[@"pid"]] = [look detailsOfSimulator:s];
      }
    }
    NSArray *servers = look.servers;
    BOOL shown = look.showsSimulators;
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_detailsAt = details ? [NSDate date] : self->_detailsAt;
      [self take:look servers:servers];
      [self take:look simulators:look.simulators details:more shown:shown];
      self->_looked = YES;
      self->_looking = NO;
      for (dispatch_block_t b in after) {
        b();
      }
      if (self->_lookAgain) {
        self->_lookAgain = NO;
        [self look];
      }
      [self changed];
    });
  });
}

// What the look says of processes known before: those that aren't there any more have ended.
- (void)take:(SRLook *)look things:(SRThings *)group {
  for (SRThing *t in group.all) {
    if (t.state != SRThingEnded && ![[look startOf:t.pid] isEqual:t.started]) {
      BOOL announced = t.stopSince != nil;
      t.state = SRThingEnded;
      t.endedAt = announced ? NSDate.distantPast : [NSDate date];   // its card said so: it goes at once
      t.problem = nil;
      t.usedNow = NO;
    }
    if (t.state == SRThingEnded && Since(t.endedAt) >= kEndedStays) {
      [group.things removeObject:t];
    }
  }
}

- (void)take:(SRLook *)look servers:(NSArray<NSDictionary *> *)found {
  NSMutableDictionary<NSNumber *, NSDictionary *> *byPid = [NSMutableDictionary dictionary];
  for (NSDictionary *s in found) {
    if (!self.sees || self.sees(s)) {
      byPid[s[@"pid"]] = s;
    }
  }
  for (SRThings *s in [_servers copy]) {
    if (!byPid[s.server[@"pid"]]) {
      [_servers removeObject:s];
      continue;
    }
    [byPid removeObjectForKey:s.server[@"pid"]];
    [self take:look things:s];
  }
  for (NSDictionary *found in byPid.allValues) {
    SRThings *s = [SRThings new];
    s.identifier = [NSString stringWithFormat:@"server-%@", found[@"pid"]];
    s.server = found;
    s.started = [look startOf:[found[@"pid"] intValue]];
    [_servers addObject:s];
    [self ask:s];
  }
}

- (void)take:(SRLook *)look simulators:(NSArray<NSDictionary *> *)found details:(NSDictionary<NSNumber *, NSDictionary *> *)details shown:(BOOL)shown {
  [self take:look things:_simulators];
  uint64_t memory = 0;
  for (NSDictionary *s in found) {
    if (self.sees && !self.sees(s)) {
      continue;
    }
    pid_t pid = [s[@"pid"] intValue];
    SRThing *t = nil;
    for (SRThing *known in _simulators.things) {
      t = [known.identifier isEqual:s[@"udid"]] ? known : t;
    }
    if (!t || t.pid != pid) {   // booted, or booted again
      SRThing *new = t ?: [SRThing new];
      new.identifier = s[@"udid"];
      new.simulator = YES;
      new.pid = pid;
      new.started = [look startOf:pid];
      new.info = s;
      new.state = SRThingBooting;   // until its device says otherwise
      new.stopSince = new.endedAt = nil;
      new.problem = nil;
      if (!t) {
        [_simulators.things addObject:new];
      }
      t = new;
    }
    NSDictionary *more = details[s[@"pid"]];
    if (more) {
      NSMutableDictionary *info = [s mutableCopy];
      [info addEntriesFromDictionary:more];
      t.info = info;
      t.memory = [more[@"memory"] unsignedLongLongValue];
      t.usedNow = more[@"owner"] != nil;
      t.user = more[@"owner"] ?: t.user;
      t.userFolder = more[@"owner"] ? more[@"cwd"] : t.userFolder;
      t.seenUsed = t.usedNow ? [NSDate date] : t.seenUsed;
    }
    t.mayHaveWindow = shown;
    memory += t.memory;
  }
  _simulators.memory = memory;
}

// ---------------------------------------------------------------- the SimRuns
- (void)askAll {
  for (SRThings *s in _servers) {
    [self ask:s];
  }
}
- (void)ask:(SRThings *)s {
  if (s.asking) {
    s.askAgain = YES;
    return;
  }
  s.asking = YES;
  s.askedAt = [NSDate date];
  NSArray<dispatch_block_t> *after = [s.afterAnswer copy];
  [s.afterAnswer removeAllObjects];
  NSString *socket = s.server[@"socket"];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSDictionary *reply = SRAskServer(socket, @{ @"action": @"list" }, 3);
    SRLook *look = [SRLook now];
    dispatch_async(dispatch_get_main_queue(), ^{
      s.asking = NO;
      s.answered = YES;
      s.answers = !reply[@"error"];
      if (s.answers) {   // else what it said before still holds for the apps that are running
        [self take:look apps:reply[@"instances"] of:s];
      }
      for (dispatch_block_t b in after) {
        b();
      }
      if (s.askAgain) {
        s.askAgain = NO;
        [self ask:s];
      }
      [self changed];
      [self takePictures];
    });
  });
}

static NSString *Slot(NSDictionary *app) {   // what makes a relaunched app the same one
  return [NSString stringWithFormat:@"%@ %@ %@ %@", app[@"bundleID"] ?: app[@"executable"], app[@"profile"], app[@"device"], app[@"cwd"]];
}

- (void)take:(SRLook *)look apps:(NSArray<NSDictionary *> *)apps of:(SRThings *)group {
  [self take:look things:group];
  NSMutableIndexSet *pids = [NSMutableIndexSet indexSet];
  for (NSDictionary *app in apps) {
    pid_t pid = [app[@"pid"] intValue];
    NSDate *started = [look startOf:pid];
    if (!started) {   // it has ended since the answer
      continue;
    }
    SRThing *t = nil, *before = nil;
    for (SRThing *known in group.things) {
      t = known.pid == pid && known.state != SRThingEnded ? known : t;
      before = !before && known.state == SRThingEnded && [Slot(known.info) isEqual:Slot(app)] ? known : before;
    }
    if (!t) {
      t = before ?: [SRThing new];
      t.identifier = t.identifier ?: [NSString stringWithFormat:@"app-%d", ++_made];
      t.pid = pid;
      t.started = started;
      t.state = SRThingRunning;
      t.stopSince = t.endedAt = nil;
      t.drawn = nil;
      if (!before) {
        [group.things addObject:t];
      }
    }
    t.info = app;
    t.memory = [look memoryOf:pid];
    t.user = app[@"owner"];
    t.userFolder = [app[@"cwd"] length] > 1 ? app[@"cwd"] : nil;   // apps that a UI test starts are in /
    [pids addIndex:(NSUInteger)pid];
  }
  group.memory = [look memoryOfTree:[group.server[@"pid"] intValue] without:pids];
}

// ---------------------------------------------------------------- pictures
- (void)takePictures {
  if (!_watching) {
    return;
  }
  for (SRThings *g in self.groups) {
    for (SRThing *t in g.things) {
      BOOL wanted = !self.wantsPicture || self.wantsPicture(t);
      if (t.state == SRThingEnded || !g.answers || t.pictureSince || Since(t.pictureAt) < kPictureEvery - kEvery / 2 || (!wanted && !t.simulator)) {
        continue;
      }
      t.pictureSince = [NSDate date];
      if (t.simulator) {
        [self pictureOfSimulator:t wanted:wanted];
      } else {
        [self pictureOfApp:t from:g.server[@"socket"]];
      }
    }
  }
}
- (void)thing:(SRThing *)t hasPicture:(CGImageRef)picture problem:(NSString *)problem {   // takes `picture` over
  t.pictureSince = nil;
  t.pictureAt = [NSDate date];
  BOOL news = picture || ![problem ?: @"" isEqual:t.pictureProblem ?: @""];
  t.pictureProblem = problem;
  if (picture) {
    [t setPicture:picture];
  }
  if (news) {
    [self changed];
  }
}

- (void)pictureOfApp:(SRThing *)t from:(NSString *)socket {
  pid_t pid = t.pid;
  NSMutableDictionary *request = [@{ @"action": @"preview", @"instance": t.instance, @"height": @(kPictureHeight) } mutableCopy];
  request[@"since"] = t.drawn;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSDictionary *reply = SRAskServer(socket, request, kPictureTakes);
    NSData *jpeg = reply[@"jpeg"];
    CGImageRef picture = NULL;
    CGImageSourceRef source = jpeg ? CGImageSourceCreateWithData((__bridge CFDataRef)jpeg, NULL) : NULL;
    if (source) {
      picture = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef)@{ (id)kCGImageSourceShouldCacheImmediately: @YES });
      CFRelease(source);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (t.pid != pid) {   // started again meanwhile
        t.pictureSince = nil;
        CGImageRelease(picture);
        return;
      }
      t.drawn = reply[@"drawn"] ?: t.drawn;
      NSString *why = reply[@"error"] ? @"It doesn't show its screen" : reply[@"unchanged"] ? nil : @"It hasn't drawn anything yet";
      [self thing:t hasPicture:picture problem:picture ? nil : why];
    });
  });
}

// With what it does: it says so itself, also when it isn't the hub that shuts it down.
- (void)pictureOfSimulator:(SRThing *)t wanted:(BOOL)wanted {
  NSDictionary *info = t.info;
  pid_t pid = t.pid;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSString *problem = nil;
    SRSimDevice *device = t->_device ?: [SRSimDevice deviceOf:info error:&problem];
    BOOL unchanged = NO, booting = device.booting, stopping = device.shuttingDown;
    CGImageRef picture = booting || stopping || !wanted ? NULL : [device newPictureOfHeight:kPictureHeight unchanged:&unchanged];
    dispatch_async(dispatch_get_main_queue(), ^{
      t->_device = device;
      if (t.pid == pid && t.state != SRThingEnded) {
        t.stopSince = stopping ? t.stopSince ?: [NSDate date] : t.stopSince;
        SRThingState state = t.stopSince ? SRThingStopping : booting ? SRThingBooting : SRThingRunning;
        if (t.state != state) {
          t.state = state;
          [self changed];
        }
      }
      [self thing:t hasPicture:picture problem:problem];
    });
  });
}

// ---------------------------------------------------------------- stopping
- (void)thing:(SRThing *)t failed:(NSString *)problem {
  pid_t pid = t.pid;
  [self lookThen:^{
    if (t.pid == pid && t.state != SRThingEnded) {   // else that is what was asked for
      t.state = t.state == SRThingStopping ? SRThingRunning : t.state;
      t.stopSince = nil;
      t.problem = problem;
    }
  }];
}

- (void)stop:(SRThing *)t {
  SRThings *group = [self groupOf:t];
  if (!group || t.state == SRThingEnded || t.stopSince) {
    return;
  }
  t.state = SRThingStopping;
  t.stopSince = [NSDate date];
  t.problem = nil;
  NSDictionary *info = t.info;
  NSString *socket = group.server[@"socket"], *instance = t.instance;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *problem = nil;
    if (t.simulator) {
      problem = [[SRSimDevice deviceOf:info error:&problem] shutDown] ?: problem;
    } else {
      NSDictionary *reply = SRAskServer(socket, @{ @"action": @"quit", @"instance": instance }, kQuitTakes);
      // one that doesn't answer may still do it, and there is -force: for when it doesn't
      problem = [reply[@"code"] isEqual:@"no_answer"] ? nil : reply[@"error"];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (problem) {
        [self thing:t failed:problem];
      } else {
        [self look];
      }
    });
  });
  [self changed];
}

- (void)kill:(pid_t)pid started:(NSDate *)started {
  if ([[[SRLook now] startOf:pid] isEqual:started]) {
    kill(pid, SIGKILL);
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{
    [self look];
  });
}
- (void)force:(SRThing *)t {
  if ([self groupOf:t]) {
    [self kill:t.pid started:t.started];
  }
}

- (void)stopServer:(SRThings *)s {
  if (!s.server || s.stopping) {
    return;
  }
  s.stopping = YES;
  s.stopSince = [NSDate date];
  NSString *socket = s.server[@"socket"];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    SRAskServer(socket, @{ @"action": @"stop" }, kQuitTakes);
    dispatch_async(dispatch_get_main_queue(), ^{
      [self look];
    });
  });
  [self changed];
}
- (void)forceServer:(SRThings *)s {
  if ([_servers containsObject:s]) {
    [self kill:[s.server[@"pid"] intValue] started:s.started];
  }
}

- (void)stopLeftBehind:(NSArray<SRThing *> *)things {
  for (SRThings *g in self.groups) {
    NSArray *here = [g.all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN %@", things]];
    dispatch_block_t stop = ^{
      for (SRThing *t in here) {
        if (g.answers && t.leftBehind) {
          [self stop:t];
        }
      }
    };
    if (!here.count) {
      continue;
    }
    if (g.server) {
      [g.afterAnswer addObject:stop];
      [self ask:g];
    } else {
      _detailsNow = YES;
      [self lookThen:stop];
    }
  }
}
@end
