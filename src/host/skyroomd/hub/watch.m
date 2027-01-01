// watch.m — see watch.h.
#import "watch.h"
#import <ImageIO/ImageIO.h>
#include <notify.h>
#import "running/running.h"
#import "simdevice.h"
#include "skyroomd_proto.h"

NSTimeInterval kSRLeftBehind = 15 * 60;
static const NSTimeInterval kEvery = 1, kCalmlyEvery = 60, kNoAnswerEvery = 5, kDetailsEvery = 5, kNewsEvery = 1, kPictureEvery = 2, kInUse = 60;
// SkyRoom kills an app that hasn't quit after 5 s; a simulator takes 3 s, and more on a busy Mac
static const NSTimeInterval kQuitTakes = 8, kShutdownTakes = 25, kPictureTakes = 5;
static const size_t kPictureHeight = 640;

static NSTimeInterval Since(NSDate *date) {
  return date ? -date.timeIntervalSinceNow : INFINITY;
}

@interface SRThing () {
@public
  SRSimDevice *_device; // used by one picture at a time
}
@property NSString *identifier;
@property(weak) SRThings *group;
@property BOOL simulator;
@property pid_t pid;
@property NSDate *started; // of the process, so that no other one with its pid is ever killed
@property NSDictionary *info;
@property uint64_t memory;
@property SRThingState state;
@property BOOL usedNow, mayHaveWindow;
@property NSDate *stopSince, *seenUsed, *pictureAt, *pictureSince; // pictureSince: one is being taken
@property NSNumber *drawn;
@property NSString *problem, *pictureProblem, *userFolder;
@end
// SRRunPlace looks up a missing repository on disk. Resolve the fallback once, off the main thread.
static void SetCheckout(NSMutableDictionary *app, NSDictionary *tree) {
  NSString *cwd = app[@"cwd"], *path = app[@"app"] ?: app[@"executable"];
  NSString *root = cwd.length > 1 ? cwd : path.stringByDeletingLastPathComponent, *folder = root.lastPathComponent;
  app[@"root"] = tree[@"root"] ?: SRWorkTreeOfRun(app)[@"root"] ?: root;
  app[@"folder"] = tree[@"folder"] ?: folder;
  app[@"branch"] = tree[@"branch"];
  app[@"repository"] = tree[@"repository"] ?: folder ?: @"No checkout";
}

@implementation SRThing
- (void)dealloc {
  CGImageRelease(_picture);
}
- (void)setPicture:(CGImageRef)picture { // takes it over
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
  return self.pictureProblem ?: Since(self.pictureSince) > kPictureTakes && self.pictureSince ? @"It doesn't show its screen"
                                                                                              : @"No picture yet";
}
- (BOOL)overdue {
  return _state == SRThingStopping && Since(_stopSince) > (_simulator ? kShutdownTakes : kQuitTakes);
}
+ (instancetype)ended:(NSDictionary *)record {
  SRThing *t = [SRThing new];
  t.identifier = record[@"launchID"];
  NSMutableDictionary *info = [record mutableCopy];
  SetCheckout(info, record);
  t.info = info;
  t.state = SRThingEnded;
  t.pid = [record[@"pid"] intValue];
  t.userFolder = record[@"cwd"];
  return t;
}
- (NSString *)instance {
  return _info[@"launchID"];
}
- (BOOL)agent {
  return !_simulator && ![_info[@"by"] isEqual:@"person"];
}
- (BOOL)needsConfirmation {
  return _simulator ? _usedNow : [_info[@"attached"] boolValue] || (self.agent && self.unused < kSRLeftBehind);
}
- (BOOL)canQuit {
  return _group.answers && (_simulator || self.instance) && (_state != SRThingStopping || self.overdue) && _state != SRThingEnded;
}
- (BOOL)canOpen {
  return _state == SRThingRunning && _group.answers && (_simulator || (self.instance && [_info[@"ready"] boolValue]));
}
- (NSTimeInterval)unused {
  if (!_simulator) {
    return [_info[@"attached"] boolValue] || !_info[@"lastUsed"] ? 0 : MAX(Since(_info[@"lastUsed"]), 0);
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
  BOOL sure = _group.answers && (_simulator ? !_mayHaveWindow && !_usedNow : self.instance && _info[@"attached"] && _info[@"watched"] && ![_info[@"watched"] boolValue]);
  return sure && _state == SRThingRunning && self.unused >= kSRLeftBehind;
}
@end

@interface SRThings ()
@property NSString *identifier;
@property NSDictionary *server;
@property NSMutableArray<SRThing *> *things;
@property NSString *runs;
@property BOOL answers, answered, asking, askAgain, stopping;
@property NSDate *askedAt, *lastAnswer, *started;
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
@end

@implementation SRWatch {
  dispatch_queue_t _queue; // where the processes are looked at
  NSTimer *_timer;
  int _token; // notify(3)
  NSMutableArray<SRThings *> *_servers;
  SRThings *_simulators;
  NSMutableArray<dispatch_block_t> *_afterLook;
  BOOL _looking, _lookAgain, _detailsNow, _looked, _pausing, _moreNews;
  NSDate *_detailsAt;
  int _made; // identifiers
}
- (instancetype)init {
  if ((self = [super init])) {
    _queue = dispatch_queue_create("com.tabonx.skyroom.hub", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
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
  NSTimeInterval every = _calm ? kCalmlyEvery : kEvery;
  _timer = [NSTimer scheduledTimerWithTimeInterval:every
                                           repeats:YES
                                             block:^(NSTimer *t) {
                                               [weakSelf beat];
                                             }];
  _timer.tolerance = every / 10;
  notify_register_dispatch(SKYROOMD_CHANGED, &_token, dispatch_get_main_queue(), ^(int token) {
    [weakSelf news];
  });
  _looked = NO;
  for (SRThings *g in _servers) {
    g.answered = NO;
  }
  _detailsNow = YES;
  [self look];
  [self askAll];
}

// The first change counts at once, those right after it together: parallel runs make dozens a second, and each asks every server.
- (void)news {
  if (_pausing) {
    _moreNews = YES;
    return;
  }
  if (!_watching) {
    return;
  }
  if (_calm) {
    [self look];
  }
  [self askAll];
  if (_onNews) {
    _onNews();
  }
  _pausing = YES;
  __weak SRWatch *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kNewsEvery * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [weakSelf resume];
  });
}
- (void)resume {
  _pausing = NO;
  if (_moreNews) {
    _moreNews = NO;
    [self news];
  }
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
    if (![[look startOf:t.pid] isEqual:t.started]) {
      t.state = SRThingEnded;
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
    if (!byPid[s.server[@"pid"]] || ![[look startOf:[s.server[@"pid"] intValue]] isEqual:s.started]) {
      for (SRThing *t in s.all) {
        t.state = SRThingEnded;
      }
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
  for (NSDictionary *s in found) {
    if (self.sees && !self.sees(s)) {
      continue;
    }
    pid_t pid = [s[@"pid"] intValue];
    SRThing *t = nil;
    for (SRThing *known in _simulators.things) {
      t = known.pid == pid ? known : t;
    }
    if (!t) {
      t = [SRThing new];
      t.identifier = [NSString stringWithFormat:@"%@-%d", s[@"udid"], ++_made];
      t.group = _simulators;
      t.simulator = YES;
      t.pid = pid;
      t.started = [look startOf:pid];
      t.info = s;
      t.state = SRThingBooting;
      [_simulators.things addObject:t];
    }
    NSDictionary *more = details[s[@"pid"]];
    if (more) {
      NSMutableDictionary *info = [s mutableCopy];
      [info addEntriesFromDictionary:more];
      t.info = info;
      t.memory = [more[@"memory"] unsignedLongLongValue];
      t.usedNow = more[@"owner"] != nil;
      t.userFolder = more[@"owner"] ? more[@"cwd"] : t.userFolder;
      t.seenUsed = t.usedNow ? [NSDate date] : t.seenUsed;
    }
    t.mayHaveWindow = shown;
  }
}

// ---------------------------------------------------------------- the SkyRooms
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
    NSDictionary *reply = SRAskServer(socket, @{@"action" : @"list"}, 3);
    NSMutableArray *apps = [NSMutableArray array];
    for (NSDictionary *info in reply[@"instances"]) {
      NSMutableDictionary *app = [info mutableCopy];
      if ([reply[@"protocol"] integerValue] != SKYROOMD_PROTOCOL) {
        [app removeObjectForKey:@"launchID"];
      }
      NSString *launch = app[@"launchID"];
      NSString *path = launch ? [reply[@"runs"] stringByAppendingPathComponent:[launch stringByAppendingPathExtension:@"plist"]] : nil;
      NSDictionary *tree = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
      if (!tree) {
        tree = SRWorkTreeOfRun(app);
      }
      SetCheckout(app, tree);
      [apps addObject:app];
    }
    SRLook *look = [SRLook now];
    dispatch_async(dispatch_get_main_queue(), ^{
      s.asking = NO;
      s.answered = YES;
      s.answers = reply[@"instances"] && [[look startOf:[s.server[@"pid"] intValue]] isEqual:s.started] && [self->_servers containsObject:s];
      if (s.answers) { // else what it said before still holds for the apps that are running
        s.lastAnswer = [NSDate date];
        s.runs = reply[@"runs"];
        [self take:look apps:apps of:s];
      }
      for (dispatch_block_t b in after) {
        b();
      }
      if (s.askAgain && (self.watching || s.afterAnswer.count)) {
        s.askAgain = NO;
        [self ask:s];
      } else if (!s.answers && self.calm) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kNoAnswerEvery * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          if (self.watching && [self->_servers containsObject:s]) {
            [self look];
            [self ask:s];
          }
        });
      }
      [self changed];
      [self takePictures];
    });
  });
}

- (void)take:(SRLook *)look apps:(NSArray<NSDictionary *> *)apps of:(SRThings *)group {
  NSMutableArray *current = [NSMutableArray array];
  for (NSDictionary *app in apps) {
    pid_t pid = [app[@"pid"] intValue];
    NSDate *started = [look startOf:pid];
    if (!started) {
      continue;
    }
    SRThing *t = nil;
    for (SRThing *known in group.things) {
      if (known.pid == pid && [started isEqual:known.started] && [known.instance ?: @"" isEqual:app[@"launchID"] ?: @""]) {
        t = known;
        break;
      }
    }
    if (!t) {
      t = [SRThing new];
      t.identifier = app[@"launchID"] ?: [NSString stringWithFormat:@"listed-%d", ++_made];
      t.group = group;
      t.pid = pid;
      t.started = started;
      t.state = SRThingRunning;
    }
    t.info = app;
    t.memory = [look memoryOf:pid];
    t.userFolder = [app[@"cwd"] length] > 1 ? app[@"cwd"] : nil;
    [current addObject:t];
  }
  for (SRThing *t in group.things) {
    if (![current containsObject:t]) {
      t.state = SRThingEnded;
    }
  }
  group.things = current;
}

// ---------------------------------------------------------------- pictures
- (void)takePictures {
  if (!_watching) {
    return;
  }
  for (SRThings *g in self.groups) {
    for (SRThing *t in g.things) {
      BOOL wanted = self.wantsPicture && self.wantsPicture(t);
      if (t.state == SRThingEnded || !g.answers || t.pictureSince || Since(t.pictureAt) < kPictureEvery - kEvery / 2 || (!t.simulator && (!wanted || !t.instance))) {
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
- (void)thing:(SRThing *)t hasPicture:(CGImageRef)picture problem:(NSString *)problem { // takes `picture` over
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
  NSMutableDictionary *request = [@{@"action" : @"preview", @"instance" : t.instance, @"height" : @(kPictureHeight)} mutableCopy];
  request[@"since"] = t.drawn;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSDictionary *reply = SRAskServer(socket, request, kPictureTakes);
    NSData *jpeg = reply[@"jpeg"];
    CGImageRef picture = NULL;
    CGImageSourceRef source = jpeg ? CGImageSourceCreateWithData((__bridge CFDataRef)jpeg, NULL) : NULL;
    if (source) {
      picture = CGImageSourceCreateImageAtIndex(source, 0, (__bridge CFDictionaryRef) @{(id)kCGImageSourceShouldCacheImmediately : @YES});
      CFRelease(source);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      t.drawn = reply[@"drawn"] ?: t.drawn;
      NSString *nothing = [t.info[@"platform"] isEqual:@"macOS"] ? @"It shows no window" : @"It hasn't drawn anything yet";
      NSString *why = reply[@"error"] ? @"It doesn't show its screen" : reply[@"unchanged"] ? nil
                                                                                            : nothing;
      [self thing:t hasPicture:picture problem:picture ? nil : why];
    });
  });
}

// A simulator can start shutting down outside the overview.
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
        SRThingState state = t.stopSince ? SRThingStopping : booting ? SRThingBooting
                                                                     : SRThingRunning;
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
    if (t.pid == pid && t.state != SRThingEnded) { // else that is what was asked for
      t.state = t.state == SRThingStopping ? SRThingRunning : t.state;
      t.stopSince = nil;
      t.problem = problem;
    }
  }];
}

- (void)open:(SRThing *)t {
  if (!t.canOpen || ![self groupOf:t]) {
    return;
  }
  t.problem = nil;
  if (t.simulator) {
    [self openSimulator:t];
    return;
  }
  NSDictionary *server = t.group.server;
  if (@available(macOS 14.0, *)) {
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:[server[@"pid"] intValue]];
    if (app) {
      [NSApp yieldActivationToApplication:app];
    }
  }
  NSString *instance = t.instance;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *problem = SRAskServer(server[@"socket"], @{@"action" : @"front", @"instance" : instance, @"owner" : SR_OWN}, 5)[@"error"];
    dispatch_async(dispatch_get_main_queue(), ^{
      if (problem) {
        [self thing:t failed:problem];
      }
    });
  });
}
- (void)openSimulator:(SRThing *)t {
  if ([NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[@"devices://device/open?id=" stringByAppendingString:t.info[@"udid"]]]]) {
    return;
  }
  NSURL *simulator = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.iphonesimulator"]; // before Xcode 27
  if (!simulator) {
    [self thing:t failed:@"Neither Xcode's Device Hub nor Simulator is there to open it"];
    return;
  }
  NSWorkspaceOpenConfiguration *how = [NSWorkspaceOpenConfiguration configuration];
  how.arguments = @[ @"-CurrentDeviceUDID", t.info[@"udid"] ];
  [NSWorkspace.sharedWorkspace openApplicationAtURL:simulator
                                      configuration:how
                                  completionHandler:^(NSRunningApplication *app, NSError *error) {
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                      if (error) {
                                        [self thing:t failed:error.localizedDescription];
                                      }
                                    });
                                  }];
}
- (void)stop:(SRThing *)t {
  [self stop:t ifUnused:NO completion:nil];
}

- (void)stop:(SRThing *)t ifUnused:(BOOL)unused completion:(void (^)(BOOL))completion {
  SRThings *group = [self groupOf:t];
  if (!group || !t.canQuit || t.stopSince) {
    if (completion) {
      completion(NO);
    }
    return;
  }
  t.state = SRThingStopping;
  t.stopSince = [NSDate date];
  t.problem = nil;
  NSDictionary *info = t.info;
  NSString *socket = group.server[@"socket"], *instance = t.instance;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *problem = nil;
    BOOL timedOut = NO, inUse = NO;
    if (t.simulator) {
      SRSimDevice *device = [SRSimDevice deviceOf:info error:&problem];
      if ([[[SRLook now] startOf:t.pid] isEqual:t.started]) {
        problem = [device shutDown] ?: problem;
      }
    } else {
      NSMutableDictionary *request = [@{@"action" : @"quit", @"instance" : instance} mutableCopy];
      if (unused) {
        request[@"ifUnused"] = @(kSRLeftBehind);
      }
      NSDictionary *reply = SRAskServer(socket, request, kQuitTakes);
      // one that doesn't answer may still do it, and there is -force: for when it doesn't
      timedOut = [reply[@"code"] isEqual:@"no_answer"];
      inUse = unused && [reply[@"code"] isEqual:@"in_use"];
      problem = timedOut ? nil : reply[@"error"];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      if (inUse) {
        if (t.state == SRThingStopping) {
          t.state = SRThingRunning;
          t.stopSince = nil;
          if (self.watching) {
            [self ask:group];
          }
          [self changed];
        }
      } else if (problem) {
        [self thing:t failed:problem];
      } else {
        [self look];
      }
      if (completion) {
        completion(!inUse && !problem && !timedOut);
      }
    });
  });
  [self changed];
}

- (void)stopUnused:(NSArray<SRThing *> *)things kept:(void (^)(NSArray<SRThing *> *))kept {
  [self recheck:things
           then:^{
             NSMutableArray *left = [NSMutableArray array];
             dispatch_group_t pending = dispatch_group_create();
             for (SRThing *t in things) {
               if (t.leftBehind) {
                 dispatch_group_enter(pending);
                 [self stop:t
                       ifUnused:YES
                     completion:^(BOOL stopped) {
                       if (!stopped && t.state != SRThingEnded) {
                         [left addObject:t];
                       }
                       dispatch_group_leave(pending);
                     }];
               } else if (t.state != SRThingEnded) {
                 [left addObject:t];
               }
             }
             dispatch_group_notify(pending, dispatch_get_main_queue(), ^{
               kept(left);
             });
           }];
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
  if (t.overdue && [self groupOf:t]) {
    [self kill:t.pid started:t.started];
  }
}

- (void)forceServer:(SRThings *)s {
  if (!s.answers && [_servers containsObject:s]) {
    s.stopping = YES;
    [self kill:[s.server[@"pid"] intValue] started:s.started];
  }
}

- (void)recheck:(NSArray<SRThing *> *)things then:(dispatch_block_t)block {
  dispatch_group_t pending = dispatch_group_create();
  for (SRThings *g in self.groups) {
    if (![g.all firstObjectCommonWithArray:things]) {
      continue;
    }
    dispatch_group_enter(pending);
    dispatch_block_t done = ^{
      dispatch_group_leave(pending);
    };
    if (g.server) {
      [g.afterAnswer addObject:done];
      [self ask:g];
    } else {
      _detailsNow = YES;
      [self lookThen:done];
    }
  }
  dispatch_group_notify(pending, dispatch_get_main_queue(), block);
}
@end
