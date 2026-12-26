// crashes.m — see crashes.h.
#import "crashes.h"
#import "device/environment.h"
#include "simrund_proto.h"
#include <notify.h>

static NSString *const kSeenKey = @"SeenCrashes";
static const NSTimeInterval kExplaining = 20;   // the Mac's crash report takes a few seconds, and doesn't always come

NSString *SRWhyItCrashed(NSDictionary *run) {
  NSDictionary *exit = run[@"exit"];
  NSString *why = exit[@"why"] ?: exit[@"reason"] ?: @"It crashed";
  return exit[@"where"] ? [NSString stringWithFormat:@"%@, %@", why, exit[@"where"]] : why;
}

@implementation SRCrashes {
  NSString *_folder;
  NSMutableSet<NSString *> *_told;   // nil: those from before are no news
  BOOL _reading, _readAgain;
}
- (instancetype)initWithRuns:(NSString *)folder {
  if ((self = [super init])) {
    _folder = folder;
    _unseen = @[];
  }
  return self;
}

static NSArray<NSDictionary *> *Unseen(NSString *folder, BOOL everyones, NSSet *seen, NSMutableSet *there) {
  NSMutableArray<NSDictionary *> *runs = [NSMutableArray array];
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
    NSDictionary *run = [name.pathExtension isEqual:@"plist"] ? [NSDictionary dictionaryWithContentsOfFile:[folder stringByAppendingPathComponent:name]] : nil;
    if (run[@"started"] && run[@"launchID"]) {
      [there addObject:run[@"launchID"]];
      if (everyones || [run[@"by"] isEqual:@"person"]) {
        [runs addObject:run];
      }
    }
  }
  [runs sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"started" ascending:NO] ]];
  NSMutableSet *later = [NSMutableSet set];   // whose newer run of which app there is
  NSMutableArray *unseen = [NSMutableArray array];
  for (NSDictionary *run in runs) {
    NSArray *app = @[ run[@"by"] ?: @"", run[@"bundleID"] ?: run[@"executable"] ?: @"" ];
    if ([run[@"crashed"] boolValue] && ![later containsObject:app] && ![seen containsObject:run[@"launchID"]]) {
      [unseen addObject:run];
    }
    [later addObject:app];
  }
  return unseen;
}
- (void)read {
  if (_reading) {
    _readAgain = YES;
    return;
  }
  _reading = YES;
  NSString *folder = _folder;
  BOOL everyones = _everyones;
  NSSet *seen = [NSSet setWithArray:[SRDefaults() stringArrayForKey:kSeenKey] ?: @[]];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSMutableSet *there = [NSMutableSet set];
    NSArray *unseen = Unseen(folder, everyones, seen, there);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_reading = NO;
      [self take:unseen there:there];
      if (self->_readAgain) {
        self->_readAgain = NO;
        [self read];
      }
    });
  });
}
- (void)take:(NSArray<NSDictionary *> *)unseen there:(NSSet *)there {
  NSArray *seen = [SRDefaults() stringArrayForKey:kSeenKey];
  NSArray *kept = [seen filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF IN %@", there]];
  if (kept.count < seen.count) {
    [SRDefaults() setObject:kept forKey:kSeenKey];
  }
  unseen = [unseen filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT launchID IN %@", kept ?: @[]]];
  BOOL first = !_told;
  _told = _told ?: [NSMutableSet set];
  for (NSDictionary *run in unseen) {
    NSTimeInterval left = kExplaining + [run[@"ended"] timeIntervalSinceNow];
    if (first || [_told containsObject:run[@"launchID"]]) {
      [_told addObject:run[@"launchID"]];
    } else if (run[@"exit"][@"why"] || left <= 0) {
      [_told addObject:run[@"launchID"]];
      if (_onCrash) {
        _onCrash(run);
      }
    } else {
      dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((left + 1) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self read];
      });
    }
  }
  if (![unseen isEqual:_unseen]) {
    _unseen = unseen;
    if (_onChange) {
      _onChange();
    }
  }
}
- (void)saw:(NSString *)launchID {
  NSArray *seen = [SRDefaults() stringArrayForKey:kSeenKey] ?: @[];
  NSString *record = [[_folder stringByAppendingPathComponent:launchID] stringByAppendingPathExtension:@"plist"];
  if ([seen containsObject:launchID] || access(record.fileSystemRepresentation, F_OK)) {
    return;
  }
  [SRDefaults() setObject:[seen arrayByAddingObject:launchID] forKey:kSeenKey];
  [self read];
  notify_post(SIMRUND_CHANGED);   // for the phone's page, or from there
}
@end
