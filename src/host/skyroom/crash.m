// crash.m — `skyroom crash`: what SkyRoom kept about apps that crashed (docs/reference.md). It reads the files SkyRoom writes,
// so it works when SkyRoom has quit.
#import "client.h"

static NSDictionary *Kept(NSString *name) {
  char dir[1024];
  skyroomd_crash_dir(dir, sizeof dir);
  NSString *path = [@(dir) stringByAppendingPathComponent:name];
  NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  return text.length && name.length > 17 ? @{ @"time": [name substringToIndex:17], @"summary": [text componentsSeparatedByString:@"\n"].firstObject, @"text": text, @"path": path } : nil;
}

// Its summary is "<name>[ — <profile>][ [<bundle ID>]] (pid <pid>) crashed: …", with no profile for the default one.
static BOOL Fits(NSDictionary *crash, NSString *app, NSString *profile) {
  NSString *summary = crash[@"summary"], *pattern = @"^(.*?)(?: — ([^\\[]+?))?(?: \\[([^\\]]+)\\])? \\(pid ([0-9]+)\\) crashed";
  NSTextCheckingResult *found = [[NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil] firstMatchInString:summary options:0
                                                                                                             range:NSMakeRange(0, summary.length)];
  NSString * (^part)(NSUInteger) = ^NSString *(NSUInteger i) {
    return [found rangeAtIndex:i].length ? [summary substringWithRange:[found rangeAtIndex:i]] : @"";
  };
  if (profile && ![part(2) isEqualToString:[profile isEqualToString:@"default"] ? @"" : profile]) {
    return NO;
  }
  return !app || [part(1) caseInsensitiveCompare:app] == NSOrderedSame || [part(3) caseInsensitiveCompare:app] == NSOrderedSame ||
         [part(4) isEqualToString:app] || [crash[@"text"] containsString:[NSString stringWithFormat:@"/DiagnosticReports/%@-20", app]];   // its executable
}

static int Crash(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  char dir[1024];
  skyroomd_crash_dir(dir, sizeof dir);
  NSString *app = rest.firstObject, *named = app;
  if ([app containsString:@"/"] || [app.pathExtension isEqualToString:@"app"]) {
    named = [NSBundle bundleWithPath:AbsolutePath(app)].bundleIdentifier ?: app.lastPathComponent.stringByDeletingPathExtension;
  }
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:@(dir) error:nil] sortedArrayUsingSelector:@selector(compare:)];
  for (NSString *name in names.reverseObjectEnumerator) {
    NSDictionary *crash = Kept(name);
    if (crash && Fits(crash, named, o[@"profile"])) {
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
const Command CrashCommand = {
  .name = @"crash",
  .does = @"why an app crashed last",
  .synopsis = @"[options] [<pid | app>]",
  .help = @"Why an app crashed last, also when SkyRoom has quit.",
  .options = OPTIONS({ @"-p, --profile", @"<name>", @"profile", @"the app that ran with this profile" },
                     { @"--list", nil, @"list", @"all that are kept" }),
  .most = 1,
  .run = Crash,
};

NSString *CrashText(NSDictionary *exit) {
  return exit[@"explanation"] ? [@"\n" stringByAppendingString:exit[@"explanation"]] : @"";
}

NSDictionary *ExitJSON(NSDictionary *exit) {
  NSMutableDictionary *e = [exit mutableCopy];
  [e removeObjectForKey:@"explanation"];
  return e;
}
