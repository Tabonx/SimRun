// crash.m — why an app crashed, from the report macOS writes to ~/Library/Logs/DiagnosticReports.
#import "client.h"

// The report on the crash of process `pid`, the newest first: a header line of JSON, then the report as JSON.
static NSDictionary *Report(NSString *process, NSNumber *pid, NSString **path) {
  NSString *dir = [@(simrund_home()) stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"];
  NSString *prefix = [process stringByAppendingString:@"-"];
  NSArray *names = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil] sortedArrayUsingSelector:@selector(compare:)];
  int looked = 0;
  for (NSString *name in names.reverseObjectEnumerator) {
    if (![name hasPrefix:prefix] || ![name.pathExtension isEqualToString:@"ips"]) {
      continue;
    }
    if (++looked > 20) {
      return nil;
    }
    *path = [dir stringByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfFile:*path encoding:NSUTF8StringEncoding error:nil];
    NSRange header = [text rangeOfString:@"\n"];
    if (header.location == NSNotFound) {
      continue;
    }
    NSData *body = [[text substringFromIndex:NSMaxRange(header)] dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *report = [NSJSONSerialization JSONObjectWithData:body options:0 error:nil];
    if ([report isKindOfClass:NSDictionary.class] && [report[@"pid"] isEqual:pid]) {
      return report;
    }
  }
  return nil;
}

NSDictionary *WithCrash(NSDictionary *exit, double wait) {
  if (![exit[@"reason"] hasPrefix:@"crashed"]) {
    return exit;
  }
  NSString *path = nil;
  NSDictionary *report = Report(exit[@"process"], exit[@"pid"], &path);
  for (; !report && wait > 0; wait -= 0.25) {
    usleep(250000);
    report = Report(exit[@"process"], exit[@"pid"], &path);
  }
  if (!report) {
    return exit;
  }
  NSMutableArray *trace = [NSMutableArray array];
  NSArray *images = report[@"usedImages"];
  for (NSDictionary *thread in report[@"threads"]) {
    if (![thread[@"triggered"] boolValue]) {
      continue;
    }
    for (NSDictionary *frame in thread[@"frames"]) {
      NSUInteger image = [frame[@"imageIndex"] unsignedIntegerValue];
      NSString *where = image < images.count ? images[image][@"name"] ?: @"?" : @"?";
      NSString *line = [NSString stringWithFormat:@"%@  %@", where, frame[@"symbol"] ?: [NSString stringWithFormat:@"+%@", frame[@"imageOffset"]]];
      if (frame[@"sourceFile"]) {
        line = [line stringByAppendingFormat:@"  (%@:%@)", frame[@"sourceFile"], frame[@"sourceLine"]];
      }
      [trace addObject:line];
      if (trace.count == 20) {
        break;
      }
    }
  }
  NSMutableDictionary *all = [exit mutableCopy];
  all[@"report"] = path;
  all[@"backtrace"] = trace;
  return all;
}

NSString *CrashText(NSDictionary *exit) {
  NSArray *trace = exit[@"backtrace"];
  return !trace.count ? @"" : [NSString stringWithFormat:@"\nIt crashed in (%@):\n    %@", exit[@"report"], [trace componentsJoinedByString:@"\n    "]];
}
