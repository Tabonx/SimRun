// overview.m — see overview.h. The messages are in docs/remote.md.
#import "overview.h"
#import "hub/history.h"
#import "hub/presentation.h"
#import "interface/crashes.h"
#include "simrund_proto.h"
#import <ImageIO/ImageIO.h>
#include <notify.h>

static const NSUInteger kLogBytes = 64 * 1024;   // a message has to stay under 256 KB

@implementation SRRemoteOverview {
  __weak id<SRRemoteHost> _host;
  NSMutableArray<SRRemotePeer *> *_pages;
  NSMutableArray<dispatch_block_t> *_waiting;   // what was asked before the runs and records were read
  SRWatch *_watch;
  SRHistory *_history;
  SRCrashes *_crashes;
  int _token;
  NSDictionary *_told;   // the last `runs`
  NSDictionary *_opened;   // the crash a page opened last: no longer news, and the history may not have it yet
  NSMutableDictionary<NSString *, NSArray *> *_pictures;   // of a run: the picture, and its message
}
- (instancetype)initWithHost:(id<SRRemoteHost>)host {
  if (!(self = [super init])) {
    return nil;
  }
  _host = host;
  _pages = [NSMutableArray array];
  _waiting = [NSMutableArray array];
  _pictures = [NSMutableDictionary dictionary];
  _token = NOTIFY_TOKEN_INVALID;
  return self;
}

- (void)start {
  __weak SRRemoteOverview *weakSelf = self;
  char runs[1024];
  simrund_runs_dir(runs, sizeof runs);
  _crashes = [[SRCrashes alloc] initWithRuns:@(runs)];
  _crashes.everyones = YES;
  _history = [SRHistory new];
  _watch = [SRWatch new];
  _watch.sees = ^BOOL(NSDictionary *found) {
    return [found[@"pid"] intValue] == getpid();
  };
  _watch.wantsPicture = ^BOOL(SRThing *thing) {
    return [weakSelf showsList];
  };
  _watch.onChange = ^{
    [weakSelf update];
  };
  _crashes.onChange = _history.onChange = _watch.onChange;
  notify_register_dispatch(SIMRUND_CHANGED, &_token, dispatch_get_main_queue(), ^(int token) {
    SRRemoteOverview *me = weakSelf;
    [me->_crashes read];
  });
  [_crashes read];
  _watch.watching = YES;
}
- (void)add:(SRRemotePeer *)page {
  [_pages addObject:page];
  if (_pages.count == 1) {
    [self start];
  }
  [page send:_told ?: [self state]];
  for (NSArray *picture in _pictures.allValues) {
    [page send:picture[1]];
  }
}
- (void)remove:(SRRemotePeer *)page {
  [_pages removeObject:page];
  if (_pages.count) {
    return;
  }
  _watch.watching = NO;
  if (_token != NOTIFY_TOKEN_INVALID) {
    notify_cancel(_token);
    _token = NOTIFY_TOKEN_INVALID;
  }
  _watch = nil;
  _history = nil;
  _crashes = nil;
  _opened = nil;
  _told = nil;
  [_pictures removeAllObjects];
  [_waiting removeAllObjects];
}
- (BOOL)showsList {
  for (SRRemotePeer *page in _pages) {
    if (!page.run) {
      return YES;
    }
  }
  return NO;
}

// ---------------------------------------------------------------- what there is
- (NSArray<SRThing *> *)runs {
  return _watch.groups.firstObject.all ?: @[];
}
- (SRThing *)run:(NSString *)launchID among:(NSArray<SRThing *> *)runs {
  for (SRThing *t in runs) {
    if ([t.identifier isEqual:launchID]) {
      return t;
    }
  }
  return nil;
}
static NSDictionary *DescribeCrash(NSDictionary *run) {
  SRThing *t = [SRThing ended:run];
  return @{ @"id": t.identifier, @"name": t.name, @"place": t.checkout, @"agent": @(t.agent), @"ended": @([run[@"ended"] timeIntervalSince1970]),
            @"why": SRWhyItCrashed(run) };
}
- (NSDictionary *)state {
  NSArray<SRThing *> *runs = SRSortedRuns(self.runs);
  NSDictionary *names = SRCheckoutNames([NSSet setWithArray:[runs valueForKey:@"checkoutKey"]]);
  NSMutableArray *list = [NSMutableArray array], *crashes = [NSMutableArray array];
  for (SRThing *t in runs) {
    NSString *key = t.checkoutKey;
    t.checkoutFolder = [names[key] substringFromIndex:[key rangeOfString:@"\n"].location];
  }
  for (SRThing *t in runs) {
    NSString *symbol = nil;
    NSColor *tint = nil;
    NSString *status = [t statusWithSymbol:&symbol tint:&tint];
    [list addObject:@{ @"id": t.identifier, @"name": t.name, @"place": [t placeAmong:runs], @"agent": @(t.agent), @"status": status, @"symbol": symbol ?: @"",
                       @"unused": @(t.leftBehind), @"quit": t.quitTitle }];
  }
  for (NSDictionary *run in _crashes.unseen) {
    [crashes addObject:DescribeCrash(run)];
  }
  return @{ @"t": @"runs", @"ready": @(_watch.ready), @"runs": list, @"crashes": crashes };
}
- (void)tell:(NSDictionary *)message {
  for (SRRemotePeer *page in _pages) {
    [page send:message];
  }
}
- (void)update {
  if (!_pages.count) {
    return;
  }
  [_history update:_watch.groups];
  if ([self run:_opened[@"launchID"] among:_history.ended]) {
    _opened = nil;
  }
  NSDictionary *state = [self state];
  if (![state isEqual:_told]) {
    _told = state;
    [self tell:state];
  }
  NSMutableDictionary *pictures = [NSMutableDictionary dictionary];
  for (SRThing *t in self.runs) {
    id picture = (__bridge id)t.picture;
    if (picture && _pictures[t.identifier][0] != picture) {
      NSDictionary *message = @{ @"t": @"picture", @"run": t.identifier, @"jpeg": JPEG((__bridge CGImageRef)picture, 240) };
      pictures[t.identifier] = @[ picture, message ];
      [self tell:message];
    } else {
      pictures[t.identifier] = _pictures[t.identifier];
    }
  }
  _pictures = pictures;
  if (self.hasRead && _waiting.count) {
    NSArray<dispatch_block_t> *waiting = [_waiting copy];
    [_waiting removeAllObjects];
    for (dispatch_block_t ask in waiting) {
      ask();
    }
  }
}
- (BOOL)hasRead {
  return _watch.ready && _history.ended && _crashes.unseen;
}

static NSString *JPEG(CGImageRef image, int size) {
  NSMutableData *data = [NSMutableData data];
  CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.jpeg"), 1, NULL);
  CGImageDestinationAddImage(to, image, (__bridge CFDictionaryRef)@{ (id)kCGImageDestinationLossyCompressionQuality: @0.7, (id)kCGImageDestinationImageMaxPixelSize: @(size) });
  CGImageDestinationFinalize(to);
  CFRelease(to);
  return [data base64EncodedStringWithOptions:0];
}

// ---------------------------------------------------------------- what the page asks for
- (void)handle:(NSDictionary *)m from:(SRRemotePeer *)page {
  if (![_pages containsObject:page]) {
    return;
  }
  if (!self.hasRead) {
    __weak SRRemoteOverview *weakSelf = self;
    [_waiting addObject:^{
      [weakSelf handle:m from:page];
    }];
    return;
  }
  NSString *t = m[@"t"], *launchID = [m[@"run"] isKindOfClass:NSString.class] ? m[@"run"] : nil;
  BOOL sure = [m[@"sure"] isEqual:@YES];
  if ([t isEqual:@"quit"]) {
    [self quit:launchID sure:sure from:page];
  } else if ([t isEqual:@"quit-unused"]) {
    [self quitUnused:[m[@"runs"] isKindOfClass:NSArray.class] ? m[@"runs"] : @[] from:page];
  } else if ([t isEqual:@"relaunch"]) {
    [self relaunch:launchID sure:sure from:page];
  } else if ([t isEqual:@"appearance"]) {
    if (page.inControl) {
      [_host switchAppearanceOf:page.run];
    }
  } else if ([t isEqual:@"crash"]) {
    [self showCrash:launchID to:page];
  } else if ([t isEqual:@"log"]) {
    [self sendLogOf:launchID after:m[@"size"] to:page];
  }
}
- (void)say:(NSString *)text to:(SRRemotePeer *)page {
  [page send:@{ @"t": @"say", @"text": text }];
}
// The page asks its person, and says it again, sure.
- (void)ask:(NSString *)verb about:(NSString *)name because:(NSString *)why for:(NSString *)t run:(NSString *)launchID to:(SRRemotePeer *)page {
  [page send:@{ @"t": @"ask", @"title": [NSString stringWithFormat:@"%@ %@?", verb, name], @"text": why, @"button": verb,
                @"then": @{ @"t": t, @"run": launchID, @"sure": @YES } }];
}

- (void)quit:(NSString *)launchID sure:(BOOL)sure from:(SRRemotePeer *)page {
  SRThing *t = [self run:launchID among:self.runs];
  if (!t) {
    [self say:@"It has already ended." to:page];
    return;
  }
  [_watch recheck:@[ t ] then:^{
    if (t.state == SRThingEnded) {
      return;
    }
    if (!t.canQuit) {
      [self say:[t.name stringByAppendingString:@" is already quitting."] to:page];
    } else if (!sure && (t.needsConfirmation || t.overdue)) {
      NSString *why = t.overdue ? @"It doesn’t quit by itself." : [self->_host costOfEnding:launchID] ?: @"It is an agent’s, and was used in the last 15 minutes.";
      [self ask:t.overdue ? @"Force Quit" : @"Quit" about:t.name because:why for:@"quit" run:launchID to:page];
    } else if (t.overdue) {
      [self->_watch force:t];
    } else {
      [self->_watch stop:t];
    }
  }];
}

- (void)quitUnused:(NSArray *)launchIDs from:(SRRemotePeer *)page {
  NSArray<SRThing *> *runs = [self.runs filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"identifier IN %@", launchIDs]];
  [_watch stopUnused:runs kept:^(NSArray<SRThing *> *kept) {
    if (kept.count) {
      [self say:[NSString stringWithFormat:@"Kept running, as in use again or not quitting: %@.", [[kept valueForKey:@"name"] componentsJoinedByString:@", "]] to:page];
    }
  }];
}

- (void)relaunch:(NSString *)launchID sure:(BOOL)sure from:(SRRemotePeer *)page {
  NSString *problem = [_host sessionOf:launchID] && !([page.run isEqual:launchID] && page.inControl) ? @"Take over first."
                    : ![_host canRelaunch:launchID] ? @"SimRun has restarted since, and no longer knows how it was launched." : nil;
  if (problem) {
    [page send:@{ @"t": @"relaunched", @"run": launchID ?: @"", @"text": problem }];
    return;
  }
  NSString *why = sure ? nil : [_host costOfEnding:launchID];
  if (why) {
    [self ask:@"Relaunch" about:[self infoOf:launchID][@"title"] ?: @"it" because:why for:@"relaunch" run:launchID to:page];
    return;
  }
  [page send:@{ @"t": @"relaunching", @"run": launchID }];
  [_host relaunch:launchID then:^(NSString *launched, NSString *why) {
    [page send:launched ? @{ @"t": @"relaunched", @"run": launchID, @"as": launched } : @{ @"t": @"relaunched", @"run": launchID, @"text": why }];
  }];
}

// ---------------------------------------------------------------- one run
- (NSDictionary *)infoOf:(NSString *)launchID {
  SRThing *t = [self run:launchID among:self.runs] ?: [self run:launchID among:_history.ended];
  for (NSDictionary *run in t ? @[] : [_crashes.unseen arrayByAddingObjectsFromArray:_opened ? @[ _opened ] : @[]]) {
    if ([run[@"launchID"] isEqual:launchID]) {
      return run;
    }
  }
  return t.info;
}

- (void)showCrash:(NSString *)launchID to:(SRRemotePeer *)page {
  NSDictionary *run = [self infoOf:launchID];
  if (![run[@"crashed"] boolValue]) {
    [page send:@{ @"t": @"crash", @"id": launchID ?: @"" }];
    return;
  }
  _opened = run;
  [_crashes saw:launchID];
  NSMutableDictionary *m = [DescribeCrash(run) mutableCopy];
  m[@"t"] = @"crash";
  m[@"why"] = run[@"exit"][@"why"] ?: run[@"exit"][@"reason"];
  m[@"where"] = run[@"exit"][@"where"];
  m[@"relaunch"] = @([_host canRelaunch:launchID]);
  CGImageSourceRef file = run[@"picture"] ? CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:run[@"picture"]], NULL) : NULL;
  CGImageRef picture = file ? CGImageSourceCreateImageAtIndex(file, 0, NULL) : NULL;
  if (picture) {
    m[@"jpeg"] = JPEG(picture, 640);
    CGImageRelease(picture);
  }
  if (file) {
    CFRelease(file);
  }
  [page send:m];
}

// The last lines of a file of `size` bytes, without what only a terminal understands.
static NSString *Tail(NSFileHandle *file, unsigned long long size) {
  unsigned long long from = size > kLogBytes ? size - kLogBytes : 0;
  if (![file seekToOffset:from error:nil]) {
    return nil;
  }
  NSData *bytes = [file readDataUpToLength:kLogBytes error:nil];
  const char *start = bytes.bytes, *newline = from && bytes.length ? memchr(start, '\n', bytes.length) : NULL;
  NSUInteger skip = newline ? (NSUInteger)(newline + 1 - start) : 0;
  while (from && !newline && skip < MIN(bytes.length, 3) && (start[skip] & 0xC0) == 0x80) {
    skip++;   // of a character cut in two
  }
  bytes = [bytes subdataWithRange:NSMakeRange(skip, bytes.length - skip)];
  NSString *text = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:bytes encoding:NSISOLatin1StringEncoding];
  return [text stringByReplacingOccurrencesOfString:@"\\x1b\\[[0-9;?]*[A-Za-z]|[\\x00-\\x08\\x0b-\\x1f\\x7f]" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
}
- (void)sendLogOf:(NSString *)launchID after:(NSNumber *)before to:(SRRemotePeer *)page {
  NSDictionary *run = [self infoOf:launchID];
  NSString *path = run[@"log"];
  NSString *none = [run[@"attached"] boolValue] ? @"Its output goes to the terminal that started it." : [run[@"logReused"] boolValue] ? @"The log now belongs to a newer run."
                 : !path ? @"There is no log of it." : nil;
  if (none) {
    [page send:@{ @"t": @"log", @"run": launchID ?: @"", @"note": none }];
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    unsigned long long size = 0;
    [file seekToEndReturningOffset:&size error:nil];
    if ([before isEqual:@(size)]) {
      return;
    }
    NSString *text = Tail(file, size);
    dispatch_async(dispatch_get_main_queue(), ^{
      [page send:text.length ? @{ @"t": @"log", @"run": launchID, @"size": @(size), @"text": text } : @{ @"t": @"log", @"run": launchID, @"size": @(size), @"note": @"No output yet." }];
    });
  });
}
@end
