// The servers keep separate histories. Keep their locations across restarts of the interface.
#import "history.h"
#import "running/running.h"
#include "skyroomd_proto.h"

@implementation SRHistory {
  NSMutableSet<NSString *> *_folders;
  NSDictionary *_stamp;
  BOOL _reading, _again;
  NSDate *_checked;
}
- (instancetype)init {
  if ((self = [super init])) {
    char dir[1024];
    skyroomd_runs_dir(dir, sizeof dir);
    _folders = [NSMutableSet setWithArray:[NSUserDefaults.standardUserDefaults stringArrayForKey:@"RunFolders"] ?: @[]];
    [_folders addObject:@(dir)];
  }
  return self;
}

- (NSSet *)folders {
  return [_folders copy];
}
static NSArray *Read(NSSet *folders, SRLook *look) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableDictionary *byLaunch = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, NSDate *> *latestStart = [NSMutableDictionary dictionary];
  for (NSString *folder in folders) {
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil]) {
      if (![name.pathExtension isEqual:@"plist"]) {
        continue;
      }
      NSString *path = [folder stringByAppendingPathComponent:name];
      NSMutableDictionary *run = [NSMutableDictionary dictionaryWithContentsOfFile:path];
      NSString *launch = run[@"launchID"];
      if (![launch isEqual:name.stringByDeletingPathExtension] || ![run[@"started"] isKindOfClass:NSDate.class]) {
        continue;
      }
      NSString *log = run[@"log"];
      if (log && (!latestStart[log] || [run[@"started"] compare:latestStart[log]] == NSOrderedDescending)) {
        latestStart[log] = run[@"started"];
      }
      if (!run[@"ended"]) {
        NSDate *server = [look startOf:[run[@"server"] intValue]];
        if (server && [server compare:run[@"started"]] != NSOrderedDescending) {
          continue;
        }
        run[@"crashed"] = @NO;
        run[@"exit"] = @{@"reason" : @"Ended with its server"};
      }
      NSString *picture = [path.stringByDeletingPathExtension stringByAppendingPathExtension:@"jpeg"];
      if ([fm fileExistsAtPath:picture]) {
        run[@"picture"] = picture;
      }
      byLaunch[launch] = run;
    }
  }
  for (NSMutableDictionary *run in byLaunch.allValues) {
    NSString *log = run[@"log"];
    if (log && [latestStart[log] compare:run[@"started"]] == NSOrderedDescending) {
      run[@"logReused"] = @YES;
    }
    // A server can disappear without recording an end. Its last output is only a lower bound.
    NSDate *last = run[@"ended"] ?: run[@"started"];
    NSDate *written = log && !run[@"logReused"] ? [fm attributesOfItemAtPath:log error:nil].fileModificationDate : nil;
    if (!run[@"ended"] && written) {
      last = [last laterDate:written];
    } else if ([written timeIntervalSinceDate:last] > 60) { // by a newer run whose record is gone
      run[@"logReused"] = @YES;
    }
    run[@"lastSeen"] = last;
  }
  NSSortDescriptor *recent = [NSSortDescriptor sortDescriptorWithKey:@"lastSeen" ascending:NO];
  NSArray *all = [byLaunch.allValues sortedArrayUsingDescriptors:@[ recent ]];
  NSIndexSet *kept = [all indexesOfObjectsPassingTest:^BOOL(NSDictionary *run, NSUInteger i, BOOL *stop) {
    return i < 50 || ([run[@"crashed"] boolValue] && [run[@"by"] isEqual:@"person"]);
  }];
  NSArray *order = @[ [NSSortDescriptor sortDescriptorWithKey:@"crashed" ascending:NO], recent ];
  NSMutableArray *ended = [NSMutableArray array];
  for (NSDictionary *info in [[all objectsAtIndexes:kept] sortedArrayUsingDescriptors:order]) {
    [ended addObject:[SRThing ended:info]];
  }
  return ended;
}

- (void)update:(NSArray<SRThings *> *)groups {
  for (SRThings *g in groups) {
    if (g.runs && ![_folders containsObject:g.runs]) {
      [_folders addObject:g.runs];
      [NSUserDefaults.standardUserDefaults setObject:_folders.allObjects forKey:@"RunFolders"];
      _checked = nil;
    }
  }
  if (_checked && -_checked.timeIntervalSinceNow < 0.8) {
    return;
  }
  if (_reading) {
    _again = YES;
    return;
  }
  _reading = YES;
  _checked = [NSDate date];
  NSSet *folders = self.folders;
  NSArray *servers = [groups valueForKey:@"identifier"];
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    NSMutableDictionary *stamp = [@{@"servers" : servers} mutableCopy];
    for (NSString *dir in folders) {
      stamp[dir] = [NSFileManager.defaultManager attributesOfItemAtPath:dir error:nil].fileModificationDate;
    }
    NSArray *ended = [stamp isEqual:self->_stamp] ? nil : Read(folders, [SRLook now]);
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_reading = NO;
      if (ended) {
        self->_stamp = stamp;
        self->_ended = ended;
        self.onChange();
      }
      if (self->_again) {
        self->_again = NO;
        [self update:groups];
      }
    });
  });
}
@end
