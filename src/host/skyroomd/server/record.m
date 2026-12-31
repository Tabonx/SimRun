// record.m — what is kept on disk of each launch (server.h, skyroomd_runs_dir): what ran, how it ended and its last
// picture, for whoever asks after the app or this SkyRoom has gone.
#import "server.h"
#import "apps/builds.h"
#include <notify.h>

static const NSUInteger kKept = 50;

static dispatch_queue_t Writes(void) {
  static dispatch_queue_t queue;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create("com.tabonx.skyroom.runs", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
  });
  return queue;
}
static NSString *Directory(void) {
  char dir[1024];
  skyroomd_runs_dir(dir, sizeof dir);
  [NSFileManager.defaultManager createDirectoryAtPath:@(dir) withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
  return @(dir);
}

// Deletes all but the newest, those in `running` and, of the older ones, the newest runs of a person: agents' runs must not push out a
// crash nobody has seen, nor the later run that says it no longer matters (interface/crashes.m).
static void Trim(NSString *dir, NSSet<NSString *> *running) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableDictionary<NSString *, NSDate *> *written = [NSMutableDictionary dictionary];
  for (NSString *name in [fm contentsOfDirectoryAtPath:dir error:nil]) {
    NSString *launch = name.stringByDeletingPathExtension;
    if ([name.pathExtension isEqual:@"plist"] && ![running containsObject:launch]) {
      written[launch] = [fm attributesOfItemAtPath:[dir stringByAppendingPathComponent:name] error:nil].fileModificationDate;
    }
  }
  NSUInteger newer = 0, persons = 0;
  for (NSString *launch in [written keysSortedByValueUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
    if (newer++ < kKept) {
      continue;
    }
    NSString *file = [dir stringByAppendingPathComponent:launch];
    NSDictionary *run = [NSDictionary dictionaryWithContentsOfFile:[file stringByAppendingPathExtension:@"plist"]];
    if ([run[@"by"] isEqual:@"person"] && persons++ < kKept) {
      continue;
    }
    for (NSString *type in @[ @"plist", @"jpeg" ]) {
      [fm removeItemAtPath:[file stringByAppendingPathExtension:type] error:nil];
    }
  }
}

@implementation SRServer (Record)
- (void)record:(SRRequest *)r {
  NSDictionary *started = nil;
  if (!r.record) {
    NSMutableDictionary *d = [[self describeInstance:r] mutableCopy];
    [d removeObjectsForKeys:@[ @"ready", @"headless", @"attached", @"suspended", @"watched", @"lastUsed" ]];
    d[@"server"] = @(getpid());
    d[@"built"] = [NSFileManager.defaultManager attributesOfItemAtPath:r.argv.firstObject error:nil].fileModificationDate;
    [d addEntriesFromDictionary:SRWorkTreeOf(d[@"cwd"]) ?: SRWorkTreeOf(r.appPath) ?: @{}];
    r.record = d;
    started = [d copy];
  }
  if (r.exitStatus || r.endedBecause) {
    r.record[@"ended"] = r.record[@"ended"] ?: [NSDate date];
    r.record[@"crashed"] = r.crash ? @YES : @NO;
    [r.record addEntriesFromDictionary:[self describeExit:r]];
  }
  NSData *data = [NSPropertyListSerialization dataWithPropertyList:r.record format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
  NSMutableSet *running = [NSMutableSet setWithArray:[_runs.running valueForKey:@"launchID"]];
  [running addObject:r.launchID];
  NSString *name = [r.launchID stringByAppendingPathExtension:@"plist"];
  dispatch_async(Writes(), ^{
    NSString *dir = Directory();
    [data writeToFile:[dir stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil];
    Trim(dir, running);
    if (started && !r.mac) {   // the interface runs only iOS apps
      SRNoteBuild(started);
    }
    notify_post(SKYROOMD_CHANGED);
  });
}

- (void)recordPictureOf:(SRRequest *)r {
  SRSession *s = r.session;
  if (r.mac) {
    return;
  }
  NSString *name = [r.launchID stringByAppendingPathExtension:@"jpeg"];
  double scale = MIN(s.screenScale ?: 1, 640 / (s.screenSize.height ?: 640));
  [s takeScreenshot:@"public.jpeg" scale:scale clip:CGRectNull then:^(NSData *jpeg, double scale, NSString *why) {
    dispatch_async(Writes(), ^{
      [jpeg writeToFile:[Directory() stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:nil];
      notify_post(SKYROOMD_CHANGED);
    });
  }];
}

- (void)flushRecords {
  dispatch_sync(Writes(), ^{});
}
@end
