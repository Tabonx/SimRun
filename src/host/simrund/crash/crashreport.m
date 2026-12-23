// crashreport.m — see crashreport.h.
#import "crashreport.h"
#include <signal.h>
#include <sys/wait.h>
#include "simrund_proto.h"

static const NSUInteger kFrames = 60, kLines = 20, kKept = 50, kMacKeeps = 25;
// macOS wrote reports 0.5 s after the end on an idle Mac, 3 s on a busy one. Being killed outright often makes none.
static const NSTimeInterval kReportWait = 20, kReportWaitKilled = 3;

static NSString *ReportsDirectory(void) {
  return [@(simrund_home()) stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"];
}

static NSString *LastLines(NSString *s, NSUInteger n) {
  NSArray *lines = [[s stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"];
  return [[lines subarrayWithRange:NSMakeRange(lines.count - MIN(n, lines.count), MIN(n, lines.count))] componentsJoinedByString:@"\n"];
}

@implementation SRCrash

+ (BOOL)isCrash:(int)status asked:(BOOL)asked {
  if (!WIFSIGNALED(status)) {
    return NO;
  }
  switch (WTERMSIG(status)) {
    case SIGHUP: case SIGINT: case SIGTERM: case SIGPIPE: return NO;
    case SIGKILL: return !asked;
    default: return YES;
  }
}

- (void)explain:(void (^)(NSString *))done {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSString *text = [self text];
    [self keep:text];
    dispatch_async(dispatch_get_main_queue(), ^{
      done(text);
    });
  });
}

- (NSString *)text {
  NSString *path = nil;
  NSDictionary *report = [self findReport:&path];
  int status = self.status;
  NSMutableString *s = [NSMutableString stringWithFormat:@"%@%@ (pid %d) crashed: %s\n", self.title,
                        self.bundleID ? [NSString stringWithFormat:@" [%@]", self.bundleID] : @"", self.pid, strsignal(WTERMSIG(status))];
  if (report) {
    [s appendString:[self describe:report]];
    [s appendFormat:@"\nfull report: %@\n", path];
  } else {
    [s appendFormat:@"macOS wrote no crash report for it%@\n", [self macHasEnough]
        ? [NSString stringWithFormat:@": it stops at %lu for one executable name", (unsigned long)kMacKeeps] : @""];
  }
  if (self.output.length) {
    [s appendFormat:@"\nlast output:\n%@\n", LastLines(self.output, kLines)];
  }
  return s;
}

// ---------------------------------------------------------------- the crash report (.ips: a line of JSON, then JSON)
- (BOOL)macHasEnough {
  NSString *prefix = [self.executable.lastPathComponent stringByAppendingString:@"-"];
  NSUInteger n = 0;
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:ReportsDirectory() error:nil]) {
    n += [name hasPrefix:prefix] && [name.pathExtension isEqualToString:@"ips"];
  }
  return n >= kMacKeeps;
}

- (NSDictionary *)findReport:(NSString **)path {
  NSString *dir = ReportsDirectory();
  int status = self.status;
  NSDate *now = [NSDate date], *since = [now dateByAddingTimeInterval:-10];
  NSDate *until = [now dateByAddingTimeInterval:WTERMSIG(status) == SIGKILL || [self macHasEnough] ? kReportWaitKilled : kReportWait];
  NSMutableSet *others = [NSMutableSet set];
  while (until.timeIntervalSinceNow > 0) {
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
      NSString *file = [dir stringByAppendingPathComponent:name];
      if (![name.pathExtension isEqualToString:@"ips"] || [others containsObject:name] ||
          [[NSFileManager.defaultManager attributesOfItemAtPath:file error:nil].fileModificationDate compare:since] == NSOrderedAscending) {
        continue;
      }
      NSString *all = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
      NSRange eol = [all rangeOfString:@"\n"];
      NSData *body = eol.length ? [[all substringFromIndex:NSMaxRange(eol)] dataUsingEncoding:NSUTF8StringEncoding] : nil;
      NSDictionary *d = body ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
      if (!d) {
        continue;   // still being written
      }
      if ([d[@"pid"] isEqual:@(self.pid)]) {
        *path = file;
        return d;
      }
      [others addObject:name];
    }
    usleep(100000);
  }
  return nil;
}

- (NSString *)describe:(NSDictionary *)d {
  NSMutableString *s = [NSMutableString string];
  NSDictionary *e = d[@"exception"], *end = d[@"termination"];
  [s appendFormat:@"%@", [@[ e[@"type"] ?: @"", e[@"signal"] ?: @"", e[@"subtype"] ?: @"" ] componentsJoinedByString:@" "]];
  [s appendFormat:@"\n%@ %@: %@\n", end[@"namespace"] ?: @"", end[@"code"] ?: @"", end[@"indicator"] ?: @""];
  for (NSString *key in @[ @"reasons", @"details" ]) {   // e.g. dyld's: which library is missing
    for (id line in end[key]) {
      [s appendFormat:@"%@\n", line];
    }
  }
  [d[@"asi"] enumerateKeysAndObjectsUsingBlock:^(NSString *image, NSArray *lines, BOOL *stop) {
    [s appendFormat:@"%@: %@\n", image, [lines componentsJoinedByString:@"\n"]];
  }];
  if ([d[@"lastExceptionBacktrace"] count]) {
    [s appendFormat:@"\nthe exception was thrown at:\n%@", [self frames:d[@"lastExceptionBacktrace"] of:d]];
    return s;
  }
  NSArray *threads = d[@"threads"];
  NSUInteger i = [d[@"faultingThread"] unsignedIntegerValue];
  if (i < threads.count) {
    NSString *name = threads[i][@"name"] ?: threads[i][@"queue"];
    [s appendFormat:@"\nthread %lu%@:\n%@", (unsigned long)i, name ? [NSString stringWithFormat:@" (%@)", name] : @"",
     [self frames:threads[i][@"frames"] of:d]];
  }
  return s;
}

- (NSString *)frames:(NSArray<NSDictionary *> *)frames of:(NSDictionary *)d {
  NSMutableString *s = [NSMutableString string];
  NSArray *images = d[@"usedImages"];
  [frames enumerateObjectsUsingBlock:^(NSDictionary *f, NSUInteger n, BOOL *stop) {
    if (n == kFrames) {
      [s appendFormat:@"  … %lu more\n", (unsigned long)(frames.count - n)];
      *stop = YES;
      return;
    }
    NSUInteger i = [f[@"imageIndex"] unsignedIntegerValue];
    NSString *image = (i < images.count ? images[i][@"name"] : nil) ?: @"???";
    NSString *where = f[@"symbol"] ? [NSString stringWithFormat:@"%@ + %@", f[@"symbol"], f[@"symbolLocation"]]
                                   : [NSString stringWithFormat:@"0x%llx", [f[@"imageOffset"] unsignedLongLongValue]];
    NSString *line = f[@"sourceFile"] ? [NSString stringWithFormat:@" (%@:%@)", f[@"sourceFile"], f[@"sourceLine"]] : @"";
    [s appendFormat:@"  %-3lu %@  %@%@\n", (unsigned long)n, [image stringByPaddingToLength:MAX(24, image.length) withString:@" " startingAtIndex:0], where, line];
  }];
  return s;
}

// ---------------------------------------------------------------- crashes/, one file each, the newest kKept
- (void)keep:(NSString *)text {
  char dir[1024];
  simrund_crash_dir(dir, sizeof dir);
  NSFileManager *fm = NSFileManager.defaultManager;
  [fm createDirectoryAtPath:@(dir) withIntermediateDirectories:YES attributes:nil error:nil];
  NSDateFormatter *f = [NSDateFormatter new];
  f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
  f.dateFormat = @"yyyy-MM-dd-HHmmss";
  NSString *title = [self.title stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
  NSString *name = [NSString stringWithFormat:@"%@ %@ %d.txt", [f stringFromDate:[NSDate date]], title, self.pid];
  [text writeToFile:[@(dir) stringByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:nil];
  NSArray *all = [[fm contentsOfDirectoryAtPath:@(dir) error:nil] sortedArrayUsingSelector:@selector(compare:)];
  for (NSUInteger i = 0; i + kKept < all.count; i++) {
    [fm removeItemAtPath:[@(dir) stringByAppendingPathComponent:all[i]] error:nil];
  }
}
@end
