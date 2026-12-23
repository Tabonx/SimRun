// crash.m — `simrun crash`: what SimRun kept about apps that crashed (docs/crashes.md). It reads the files SimRun writes,
// so it works when SimRun has quit.
#import "client.h"

static NSDictionary *Kept(NSString *name) {
  char dir[1024];
  simrund_crash_dir(dir, sizeof dir);
  NSString *path = [@(dir) stringByAppendingPathComponent:name];
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  return text.length && name.length > 17 ? @{ @"time": [name substringToIndex:17], @"summary": [text componentsSeparatedByString:@"\n"].firstObject, @"text": text, @"path": path } : nil;
}

static BOOL IsOf(NSString *app, NSDictionary *crash) {
  NSString *summary = crash[@"summary"];
  return [summary rangeOfString:[NSString stringWithFormat:@"[%@]", app] options:NSCaseInsensitiveSearch].length ||
      [summary rangeOfString:[NSString stringWithFormat:@"(pid %@)", app]].length ||
      [summary rangeOfString:app options:NSCaseInsensitiveSearch | NSAnchoredSearch].length;
}

int Crash(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"--list": @"list" }, @[ @"--list" ], 0, 1, o, rest)) {
    return kUsage;
  }
  char dir[1024];
  simrund_crash_dir(dir, sizeof dir);
  NSString *app = rest.firstObject;
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:@(dir) error:nil] sortedArrayUsingSelector:@selector(compare:)];
  for (NSString *name in names.reverseObjectEnumerator) {
    NSDictionary *crash = Kept(name);
    if (crash && (!app || IsOf(app, crash))) {
      [found addObject:crash];
    }
  }
  if (o[@"list"]) {
    if (gJSON) {
      PrintJSON(@{ @"crashes": found });
      return kOK;
    }
    for (NSDictionary *crash in found) {
      Print([NSString stringWithFormat:@"%@  %@", crash[@"time"], crash[@"summary"]]);
    }
    return kOK;
  }
  if (!found.count) {
    return FailWith(Error(@"no_crash", @"no crash%@%@", app ? @" of " : @"", app ?: @""), nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"crash": found[0] });
  } else {
    Print([NSString stringWithFormat:@"%@\n%@", found[0][@"time"], found[0][@"text"]]);
  }
  return kOK;
}

NSString *CrashText(NSDictionary *exit) {
  return exit[@"explanation"] ? [@"\n" stringByAppendingString:exit[@"explanation"]] : @"";
}

NSDictionary *ExitJSON(NSDictionary *exit) {
  NSMutableDictionary *e = [exit mutableCopy];
  [e removeObjectForKey:@"explanation"];
  return e;
}
