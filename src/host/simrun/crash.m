// crash.m — see crash.h. Reads the files SimRun writes, so it works when SimRun has quit.
#import "crash.h"
#include "simrund_proto.h"

int CrashCommand(NSArray<NSString *> *args) {
  NSString *app = [args.firstObject isEqualToString:@"--list"] ? nil : args.firstObject;
  BOOL list = [args containsObject:@"--list"];
  if ((NSInteger)args.count > (app ? 1 : list)) {
    fputs("usage: simrun crash [<pid | app>] | --list\n", stderr);
    return 2;
  }
  char dir[1024];
  simrund_crash_dir(dir, sizeof dir);
  NSArray *all = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:@(dir) error:nil] sortedArrayUsingSelector:@selector(compare:)];
  for (NSString *name in all.reverseObjectEnumerator) {
    NSString *path = [@(dir) stringByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSString *first = [text componentsSeparatedByString:@"\n"].firstObject;
    if (list) {
      printf("%.17s  %s\n", name.UTF8String, first.UTF8String);
      continue;
    }
    if (!app || [first rangeOfString:[NSString stringWithFormat:@"[%@]", app] options:NSCaseInsensitiveSearch].length ||
        [first rangeOfString:[NSString stringWithFormat:@"(pid %@)", app]].length ||
        [first rangeOfString:app options:NSCaseInsensitiveSearch | NSAnchoredSearch].length) {
      printf("%.17s\n%s", name.UTF8String, text.UTF8String);
      return 0;
    }
  }
  if (list) {
    return 0;
  }
  fprintf(stderr, "simrun: no crash%s%s\n", app ? " of " : "", app.UTF8String ?: "");
  return 1;
}
