// launches.m — a run, where it stands, and who has which profile (server.h).
#import "server.h"

@interface SRRequest ()
@property SRRunState state;
@property (readonly, getter=isOver) BOOL over;
- (void)moved;
@end

@implementation SRClaim
- (SRRequest *)run {
  return nil;
}
- (BOOL)isIn:(NSString *)profile of:(NSString *)ident {
  return [self.identifier isEqualToString:ident] && [SREnvironment profile:_profile isProfile:profile];
}
@end

@implementation SRRequest {
  NSMutableArray<dispatch_block_t> *_afterExit;
  NSDate *_lastUsed;
  pid_t _pid;
}
- (SRRequest *)run {
  return self;
}
- (BOOL)isRunning {
  return _state == SRRunRunning || _state == SRRunUsable;
}
- (pid_t)pid {
  return _session ? _session.pid : _pid;
}
- (NSString *)owner {
  return SRString(_request, @"owner");
}
- (BOOL)byPerson {
  return SRIsPerson(self.owner);
}
- (NSDate *)lastUsed {
  return [_lastUsed laterDate:_session.lastInput ?: _lastUsed];
}
- (void)setLastUsed:(NSDate *)date {
  _lastUsed = date;
}
- (void)askedFor {
  _lastUsed = _lastAsked = [NSDate date];
}
- (NSString *)identifier {   // found once: its bundle may be gone while it runs, or later (a clean build)
  return super.identifier = super.identifier ?: [SREnvironment containerIdentifierForExecutable:_argv.firstObject];
}
- (BOOL)isOver {
  return _state == SRRunEnded || _state == SRRunRefused;
}
- (void)afterExit:(dispatch_block_t)block {
  if (self.over) {
    block();
    return;
  }
  _afterExit = _afterExit ?: [NSMutableArray array];
  [_afterExit addObject:[block copy]];
}
- (void)closeOutput {
  for (NSNumber *fd in @[ @(_fd0), @(_fd1), @(_fd2) ]) {
    if (fd.intValue >= 0) {
      close(fd.intValue);
    }
  }
  _fd0 = _fd1 = _fd2 = -1;
}
- (void)didExit:(int)status {
  _exitStatus = @(status);
  _pid = _session.pid;
  _lastUsed = self.lastUsed;
  if (_session.windowOpen) {
    _endedSession = _session;
  } else {
    _endedSession = _replaces.endedSession;
    _replaces.endedSession = nil;
  }
  _replaces = nil;
  _session = nil;
}
- (void)moved {
  void (^tell)(SRRequest *) = _onMove;
  if (_state == SRRunUsable || self.over) {
    _onMove = nil;
  }
  if (tell) {
    tell(self);
  }
  if (!self.over) {
    return;
  }
  NSArray *blocks = _afterExit;
  _afterExit = nil;
  for (dispatch_block_t b in blocks) {
    b();
  }
}
- (instancetype)init {
  if ((self = [super init])) {
    _fd0 = _fd1 = _fd2 = -1;
    _started = _lastUsed = [NSDate date];
    _launchID = NSUUID.UUID.UUIDString;
  }
  return self;
}
@end

static BOOL CanMove(SRRunState from, SRRunState to) {
  switch (to) {
    case SRRunNew:
      return NO;
    case SRRunWaiting:
      return from == SRRunNew;
    case SRRunStarting:
      return from == SRRunWaiting;
    case SRRunRunning:
      return from == SRRunStarting;
    case SRRunUsable:
      return from == SRRunRunning;
    case SRRunEnded:
      return from == SRRunRunning || from == SRRunUsable;
    case SRRunGivenUp:
      return from == SRRunWaiting || from == SRRunStarting;
    case SRRunRefused:
      return from == SRRunNew || from == SRRunGivenUp;
  }
}

static const NSUInteger kEndedKept = 100;

@implementation SRLaunches {
  NSMutableArray<SRRequest *> *_runs;
  NSMutableArray<SRClaim *> *_restores;
}
- (instancetype)init {
  if ((self = [super init])) {
    _runs = [NSMutableArray array];
    _restores = [NSMutableArray array];
  }
  return self;
}
- (NSArray<SRRequest *> *)runsThat:(BOOL (^)(SRRequest *r))match {
  return [_runs filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRequest *r, id bindings) {
    return match(r);
  }]];
}
- (NSArray<SRRequest *> *)running {
  return [self runsThat:^BOOL(SRRequest *r) {
    return r.running;
  }];
}
- (NSArray<SRRequest *> *)unfinished {
  return [self.running arrayByAddingObjectsFromArray:[self runsThat:^BOOL(SRRequest *r) {
    return !r.running && r.state != SRRunEnded;
  }]];
}
- (NSArray<SRRequest *> *)ended {
  return [self runsThat:^BOOL(SRRequest *r) {
    return r.state == SRRunEnded;
  }];
}
- (NSArray<SRClaim *> *)claims {
  return [(NSArray<SRClaim *> *)self.unfinished arrayByAddingObjectsFromArray:_restores];
}
- (BOOL)isBusy {
  return self.claims.count > 0;
}

- (BOOL)move:(SRRequest *)r to:(SRRunState)state {
  if (!CanMove(r.state, state)) {
    LOG(@"%@ (%@) can't go from state %ld to %ld", r.title, r.launchID, (long)r.state, (long)state);
    return NO;
  }
  r.state = state;
  if (state != SRRunUsable) {   // else the last one to move is the last one in the list
    [_runs removeObject:r];
    [_runs addObject:r];
  }
  if (state == SRRunRefused) {
    [_runs removeObject:r];
  }
  if (self.ended.count > kEndedKept) {
    [_runs removeObject:[self runsThat:^BOOL(SRRequest *old) {
      return old.state == SRRunEnded && !old.endedSession;
    }].firstObject];
  }
  [r moved];
  return YES;
}
- (void)giveUp:(SRRequest *)r because:(NSString *)why {
  if (!why) {
    return;
  }
  if (r.running) {
    [r.session terminate];
  } else if (r.state == SRRunWaiting || r.state == SRRunStarting) {
    r.problem = why;
    [self move:r to:SRRunGivenUp];
  }
}

// The one that it starts again, those in its profile that may end if that gets other data, and those that are quitting there.
- (BOOL)run:(SRRequest *)other endsFor:(SRClaim *)c {
  return other.running && (other == c.run.replaces || ([other isIn:c.profile of:c.identifier] && ((c.data && (!c.ends || [c.ends containsObject:other.launchID])) || (other.session.terminated && c.run.appPath && !c.run.client))));
}
- (NSArray<SRRequest *> *)endingFor:(SRClaim *)c {
  return c.run.state == SRRunGivenUp ? @[] : [self runsThat:^BOOL(SRRequest *r) {
    return [self run:r endsFor:c];
  }];
}
- (SRClaim *)hold:(SRClaim *)c {
  BOOL alone = c.data || (c.run.appPath && !c.run.client);
  for (SRClaim *other in self.claims) {
    if (other.run.state != SRRunGivenUp &&
        ((c.run.replaces && other.run.replaces == c.run.replaces) ||
         ([other isIn:c.profile of:c.identifier] && (other.data || (alone && ![self run:other.run endsFor:c]))))) {
      return other;
    }
  }
  if (c.run) {
    [self move:c.run to:SRRunWaiting];
  } else {
    [_restores addObject:c];
  }
  return nil;
}
- (void)letGo:(SRClaim *)restore {
  [_restores removeObject:restore];
}
- (BOOL)isUsed:(NSString *)profile of:(NSString *)ident {
  for (SRClaim *c in self.claims) {
    if ([c isIn:profile of:ident]) {
      return YES;
    }
  }
  return NO;
}
@end
