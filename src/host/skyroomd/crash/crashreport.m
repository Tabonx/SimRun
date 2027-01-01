// crashreport.m — see crashreport.h.
#import "crashreport.h"
#include <sys/stat.h>
#include <signal.h>
#include <libproc.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <uuid/uuid.h>
#include "skyroomd_proto.h"

static const NSUInteger kFrames = 60, kLines = 20, kKept = 50, kMacKeeps = 25;
// Being killed outright often makes none.
static const NSTimeInterval kReportWait = 20, kReportWaitKilled = 3, kReportWaitHandled = 1;

static NSString *ReportsDirectory(void) {
  return [@(skyroomd_home()) stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"];
}

// An .ips file: a line of JSON, then the report as JSON. nil while it is still being written.
static NSDictionary *Report(NSString *file) {
  NSString *all = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
  NSRange eol = [all rangeOfString:@"\n"];
  NSData *body = eol.length ? [[all substringFromIndex:NSMaxRange(eol)] dataUsingEncoding:NSUTF8StringEncoding] : nil;
  return body ? [NSJSONSerialization JSONObjectWithData:body options:0 error:nil] : nil;
}

static NSString *LastLines(NSString *s, NSUInteger n) {
  NSArray *lines = [[s stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"];
  return [[lines subarrayWithRange:NSMakeRange(lines.count - MIN(n, lines.count), MIN(n, lines.count))] componentsJoinedByString:@"\n"];
}

// The exception that ended the app, as the app printed it: macOS's report has neither its reason nor the managed frames of .NET.
static NSString *Uncaught(NSString *output) {
  NSString *pattern = @"^(?:.*?(?=\\*\\*\\* Terminating app due to uncaught exception )|Unhandled exception[.:]\\s+)"
                      @"(.+(?:\\n(?!\\*\\*\\* |\\d{4}-\\d\\d-\\d\\d |\\n).*){0,60})";
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern
      options:NSRegularExpressionAnchorsMatchLines | NSRegularExpressionCaseInsensitive error:nil];
  NSTextCheckingResult *last = output ? [re matchesInString:output options:0 range:NSMakeRange(0, output.length)].lastObject : nil;
  return last ? [output substringWithRange:[last rangeAtIndex:1]] : nil;
}
// The first frame whose source is on this Mac: a library's has the path of the machine that built it.
static NSString *ManagedPlace(NSString *exception) {
  NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@" in (/.+):line (\\d+)" options:0 error:nil];
  for (NSTextCheckingResult *m in exception ? [re matchesInString:exception options:0 range:NSMakeRange(0, exception.length)] : @[]) {
    NSString *file = [exception substringWithRange:[m rangeAtIndex:1]];
    if ([NSFileManager.defaultManager fileExistsAtPath:file]) {
      return [NSString stringWithFormat:@"%@:%@", file.lastPathComponent, [exception substringWithRange:[m rangeAtIndex:2]]];
    }
  }
  return nil;
}

@implementation SRCrash {
  NSMutableArray<dispatch_block_t> *_waiting;
  BOOL _handled;   // macOS dealt with a crash of this name, and there was no report of this one
}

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

- (void)whenExplained:(dispatch_block_t)block {
  if (_text) {
    block();
    return;
  }
  _waiting = _waiting ?: [NSMutableArray array];
  [_waiting addObject:[block copy]];
}

- (void)explain {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSMutableDictionary *details = [NSMutableDictionary dictionary];
    NSString *text = [self explanationWithDetails:details];
    [self keep:text];
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_text = text;
      self->_details = details;
      NSArray *blocks = self->_waiting;
      self->_waiting = nil;
      for (dispatch_block_t b in blocks) {
        b();
      }
    });
  });
}

- (NSString *)explanationWithDetails:(NSMutableDictionary *)details {
  NSString *output = self.logPath ? [NSString stringWithContentsOfFile:self.logPath encoding:NSUTF8StringEncoding error:nil] : nil;
  NSString *path = nil, *why;
  NSArray *trace = nil;
  NSDate *now = [NSDate date];
  NSDictionary *report = [self findReport:&path], *earlier;
  int status = self.status;
  NSString *exception = WTERMSIG(status) == SIGABRT ? Uncaught(output) : nil;
  BOOL refused = !report && _handled;
  earlier = refused ? [self reportMarkedSince:now path:&path] : nil;
  if (report) {
    why = [NSString stringWithFormat:@"%@\nfull report: %@", [self describe:report backtrace:&trace], path];
    details[@"backtrace"] = trace;
    details[@"why"] = Gist(report);
    details[@"where"] = Place(report);
    details[@"report"] = path;
  } else if (earlier) {   // only said here: nothing proves that it is the same crash
    why = [NSString stringWithFormat:@"macOS wrote no report of this crash, as it has %lu for this executable name. Most likely it is the same as this earlier one:\n%@\n"
                                     @"full report of the earlier one: %@", (unsigned long)kMacKeeps, [self describe:earlier backtrace:&trace], path];
  } else {
    why = [@"macOS wrote no crash report for it" stringByAppendingString:refused
        ? [NSString stringWithFormat:@". It %@drops some when several processes crash at once, and it stops at %lu for one executable name, deleted ones included. "
                                     @"Then it writes them again for a copy of the app whose executable has another name",
                                     WTERMSIG(status) == SIGKILL ? @"makes none of a process that another one killed, " : @"", (unsigned long)kMacKeeps] : @""];
  }
  if (exception) {
    why = [NSString stringWithFormat:@"%@\n\n%@", exception, why];
    details[@"why"] = FirstLine(exception);
    details[@"where"] = ManagedPlace(exception) ?: details[@"where"];
  }
  details[@"explanation"] = why;
  return [NSString stringWithFormat:@"%@%@ (pid %d) crashed: %s\n%@\n%@", self.title,
          self.bundleID ? [NSString stringWithFormat:@" [%@]", self.bundleID] : @"", self.pid, strsignal(WTERMSIG(status)), why,
          output.length ? [NSString stringWithFormat:@"\nlast output:\n%@\n", LastLines(output, kLines)] : @""];
}

// ---------------------------------------------------------------- the crash report
// The processes that write reports, one per crash: half a second on an idle Mac, 40 s on a busy one.
static NSSet<NSNumber *> *ReportWriters(void) {
  NSMutableSet *writers = [NSMutableSet set];
  pid_t pids[8192];
  int n = proc_listallpids(pids, sizeof pids);
  for (int i = 0; i < n; i++) {
    char name[64];
    if (proc_name(pids[i], name, sizeof name) > 0 && !strcmp(name, "ReportCrashService")) {
      [writers addObject:@(pids[i])];
    }
  }
  return writers;
}

// macOS writes it for each executable name once it has saved the report of a crash, or refused to. It counts the reports
// itself: the folder can be empty when it refuses, and hold more than that when it doesn't.
- (BOOL)handledSince:(NSDate *)crash {
  uuid_t host;
  uuid_string_t uuid;
  struct timespec wait = {0};
  if (gethostuuid(host, &wait)) {
    return NO;
  }
  uuid_unparse_upper(host, uuid);
  NSString *file = [NSString stringWithFormat:@"%s/Library/Application Support/CrashReporter/%@_%s.plist", skyroomd_home(),
                    self.executable.lastPathComponent, uuid];
  struct stat s;
  return !stat(file.fileSystemRepresentation, &s) && s.st_mtimespec.tv_sec + s.st_mtimespec.tv_nsec / 1e9 > crash.timeIntervalSince1970;
}

- (NSDictionary *)findReport:(NSString **)path {
  NSString *dir = ReportsDirectory();
  int status = self.status;
  NSDate *now = [NSDate date], *since = [now dateByAddingTimeInterval:-10];
  NSDate *due = [now dateByAddingTimeInterval:WTERMSIG(status) == SIGKILL ? kReportWaitKilled : kReportWait], *until = due;
  NSSet *writers = nil;
  NSMutableSet *others = [NSMutableSet set];
  struct timespec listed = {0};
  BOOL unfinished = NO;
  for (; until.timeIntervalSinceNow > 0; usleep(100000)) {
    if (!_handled && [self handledSince:now]) {
      _handled = YES;
      due = until = [NSDate dateWithTimeIntervalSinceNow:kReportWaitHandled];
    }
    NSSet *writing = _handled || WTERMSIG(status) == SIGKILL ? nil : ReportWriters();
    if (due.timeIntervalSinceNow > 0) {   // ours may be among them, but not among those that start later
      writers = writing;
    }
    if ([writers intersectsSet:writing]) {
      until = [until laterDate:[NSDate dateWithTimeIntervalSinceNow:kReportWaitKilled]];
    }
    struct stat folder;
    if (stat(dir.fileSystemRepresentation, &folder) || (!unfinished && !memcmp(&listed, &folder.st_mtimespec, sizeof listed))) {
      continue;   // thousands of reports, and none is new
    }
    listed = folder.st_mtimespec;
    unfinished = NO;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
      NSString *file = [dir stringByAppendingPathComponent:name];
      struct stat s;
      if ([others containsObject:name] || ![name.pathExtension isEqualToString:@"ips"] || stat(file.fileSystemRepresentation, &s)) {
        continue;
      }
      if (s.st_mtimespec.tv_sec < floor(since.timeIntervalSince1970)) {
        [others addObject:name];
        continue;
      }
      NSDictionary *d = Report(file);
      if (!d) {   // ours may be the last one that macOS writes
        unfinished = YES;
        if ([name hasPrefix:[self.executable.lastPathComponent stringByAppendingString:@"-"]]) {
          until = [until laterDate:[[NSDate dateWithTimeIntervalSinceNow:kReportWaitKilled] earlierDate:[now dateByAddingTimeInterval:kReportWait]]];
        }
        continue;
      }
      if ([d[@"pid"] isEqual:@(self.pid)]) {
        *path = file;
        _handled = NO;
        return d;
      }
      [others addObject:name];
    }
  }
  return nil;
}

// At its limit macOS saves a crash with a backtrace that it doesn't have yet in place of one that it has twice. Of any other it only marks
// the report that it has. nil if it has marked two, for one is then of another process, or if that one died of another signal.
- (NSDictionary *)reportMarkedSince:(NSDate *)crash path:(NSString **)path {
  int status = self.status;
  NSString *dir = ReportsDirectory(), *program = self.executable.lastPathComponent;
  NSString *signal = [NSString stringWithFormat:@"SIG%s", sys_signame[WTERMSIG(status)]].uppercaseString;
  NSDictionary *found = nil;
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]) {
    NSString *file = [dir stringByAppendingPathComponent:name];
    struct stat s;
    if (![name hasPrefix:[program stringByAppendingString:@"-"]] || stat(file.fileSystemRepresentation, &s) ||
        s.st_ctimespec.tv_sec + s.st_ctimespec.tv_nsec / 1e9 < crash.timeIntervalSince1970 || getxattr(file.fileSystemRepresentation, "Multiple", NULL, 0, 0, 0) < 0) {
      continue;
    }
    NSDictionary *d = Report(file);
    NSString *its = d[@"exception"][@"signal"] ?: @"SIGKILL";   // EXC_GUARD has none, and a wrong signature "SIGKILL (Code Signature Invalid)"
    if (![d[@"procName"] isEqual:program] || ![its hasPrefix:signal]) {
      continue;
    }
    if (found) {
      return nil;
    }
    found = d;
    *path = file;
  }
  return found;
}

static NSString *FirstLine(NSString *s) {
  s = [s componentsSeparatedByString:@"\n"].firstObject;
  return s.length > 300 ? [[s substringToIndex:300] stringByAppendingString:@"…"] : s;
}
// The longest of what dyld, Swift or the frameworks said when they ended it, else the kind of bad access. Often nothing.
static NSString *Gist(NSDictionary *d) {
  NSString *gist = nil;
  for (NSArray *lines in [d[@"asi"] allValues] ?: @[]) {
    for (NSString *line in lines) {
      gist = line.length > gist.length ? line : gist;
    }
  }
  return FirstLine([d[@"termination"][@"reasons"] firstObject] ?: gist ?: d[@"exception"][@"subtype"]);
}

static NSArray<NSDictionary *> *Trace(NSDictionary *d) {
  NSUInteger i = [d[@"faultingThread"] unsignedIntegerValue];
  return [d[@"lastExceptionBacktrace"] count] ? d[@"lastExceptionBacktrace"] : i < [d[@"threads"] count] ? d[@"threads"][i][@"frames"] : nil;
}
// The first line of source in the backtrace.
static NSString *Place(NSDictionary *d) {
  for (NSDictionary *f in Trace(d)) {
    if ([f[@"sourceLine"] intValue] && ![f[@"sourceFile"] hasPrefix:@"<"]) {   // <compiler-generated>
      return [NSString stringWithFormat:@"%@:%@", f[@"sourceFile"], f[@"sourceLine"]];
    }
  }
  return nil;
}

- (NSString *)describe:(NSDictionary *)d backtrace:(NSArray **)trace {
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
    *trace = [self frames:d[@"lastExceptionBacktrace"] of:d];
    [s appendFormat:@"\nthe exception was thrown at:\n%@\n", [*trace componentsJoinedByString:@"\n"]];
    return s;
  }
  NSArray *threads = d[@"threads"];
  NSUInteger i = [d[@"faultingThread"] unsignedIntegerValue];
  if (i < threads.count) {
    NSString *name = threads[i][@"name"] ?: threads[i][@"queue"];
    *trace = [self frames:threads[i][@"frames"] of:d];
    [s appendFormat:@"\nthread %lu%@:\n%@\n", (unsigned long)i, name ? [NSString stringWithFormat:@" (%@)", name] : @"",
     [*trace componentsJoinedByString:@"\n"]];
  }
  return s;
}

- (NSArray<NSString *> *)frames:(NSArray<NSDictionary *> *)frames of:(NSDictionary *)d {
  NSMutableArray *lines = [NSMutableArray array];
  NSArray *images = d[@"usedImages"];
  [frames enumerateObjectsUsingBlock:^(NSDictionary *f, NSUInteger n, BOOL *stop) {
    if (n == kFrames) {
      [lines addObject:[NSString stringWithFormat:@"  … %lu more", (unsigned long)(frames.count - n)]];
      *stop = YES;
      return;
    }
    NSUInteger i = [f[@"imageIndex"] unsignedIntegerValue];
    NSString *image = (i < images.count ? images[i][@"name"] : nil) ?: @"???";
    NSString *where = f[@"symbol"] ? [NSString stringWithFormat:@"%@ + %@", f[@"symbol"], f[@"symbolLocation"]]
                                   : [NSString stringWithFormat:@"0x%llx", [f[@"imageOffset"] unsignedLongLongValue]];
    NSString *line = f[@"sourceFile"] ? [NSString stringWithFormat:@" (%@:%@)", f[@"sourceFile"], f[@"sourceLine"]] : @"";
    [lines addObject:[NSString stringWithFormat:@"  %-3lu %@  %@%@", (unsigned long)n,
                      [image stringByPaddingToLength:MAX(24, image.length) withString:@" " startingAtIndex:0], where, line]];
  }];
  return lines;
}

// ---------------------------------------------------------------- crashes/, one file each, the newest kKept
- (void)keep:(NSString *)text {
  char dir[1024];
  skyroomd_crash_dir(dir, sizeof dir);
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
