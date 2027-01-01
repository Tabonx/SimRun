// eval.m — `skyroom eval`: a script, run in a running app.
#import "client.h"
#include <sys/stat.h>

NSString *Quoted(NSString *s) {
  NSData *d = [NSJSONSerialization dataWithJSONObject:s options:NSJSONWritingFragmentsAllowed error:nil];
  return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

// What an agent names an element by: a snapshot's ref (e12), a locator (getByRole("button", { name: "Save" }), with or
// without app.) or else the text it has.
NSString *Target(NSString *target) {
  if ([target rangeOfString:@"^e[0-9]+$" options:NSRegularExpressionSearch].location != NSNotFound) {
    return [NSString stringWithFormat:@"app.ref(%@)", Quoted(target)];
  }
  if ([target rangeOfString:@"^(app\\.)?(getBy[A-Z][A-Za-z]+|ref)\\(" options:NSRegularExpressionSearch].location != NSNotFound) {
    return [target hasPrefix:@"app."] ? target : [@"app." stringByAppendingString:target];
  }
  return [NSString stringWithFormat:@"app.getByText(%@)", Quoted(target)];
}

// A shell gives a command a pipe or a file to read a script from. The stdin an agent's commands inherit is neither, and
// may never end.
static BOOL ScriptOnStdin(void) {
  struct stat st;
  return !fstat(0, &st) && (S_ISFIFO(st.st_mode) || S_ISREG(st.st_mode));
}

int Eval(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  if (rest.count == 2 && [rest[1] isEqual:@"-"] && !o[@"file"]) {
    [rest removeLastObject];
    o[@"file"] = @"-";
  }
  if (rest.count == 2 && o[@"file"]) {
    return Usage();
  }
  NSString *source = rest.count == 2 ? rest[1] : o[@"snapshot"] && !o[@"file"] && !ScriptOnStdin() ? @"" : nil;
  if (!source) {
    NSString *file = o[@"file"] ?: (ScriptOnStdin() ? @"-" : nil);
    if (!file) {
      return Usage();
    }
    NSData *data = [file isEqualToString:@"-"] ? [NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile] : [NSData dataWithContentsOfFile:file];
    if (!data) {
      return Fail(@"cannot read %@", file);
    }
    source = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!source) {
      return Fail(@"%@ isn't UTF-8 text", [file isEqualToString:@"-"] ? @"stdin" : file);
    }
  }
  if (![source stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length && !o[@"snapshot"]) {
    return FailWith(Error(@"usage", @"the script is empty"), nil);
  }
  double timeout = o[@"timeout"] ? [o[@"timeout"] doubleValue] : 60;
  NSMutableDictionary *req = [@{ @"action": @"eval", @"instance": rest[0], @"source": source, @"timeout": @(timeout), @"json": @(gJSON),
                                 @"cwd": NSFileManager.defaultManager.currentDirectoryPath } mutableCopy];
  req[@"profile"] = o[@"profile"];
  req[@"snapshot"] = o[@"snapshot"];
  req[@"troubles"] = @YES;
  req[@"video"] = o[@"video"] ? AbsolutePath(o[@"video"]) : nil;
  req[@"sheet"] = o[@"sheet"] ? AbsolutePath(o[@"sheet"]) : nil;

  NSMutableArray *console = [NSMutableArray array], *warnings = [NSMutableArray array];
  if (timeout >= 1000) {   // said before the script runs that long
    NSString *w = [NSString stringWithFormat:@"--timeout is in seconds, unlike the timeouts in a script: this is %.0f minutes", timeout / 60];
    if (gJSON) {
      [warnings addObject:w];
    } else {
      fprintf(stderr, "warning: %s\n", w.UTF8String);
    }
  }
  __block NSString *screen = nil;
  NSDictionary *last = Ask(req, NO, timeout > 0 ? timeout * (req[@"video"] || req[@"sheet"] ? 4 : 1) + 30 : 0, ^(NSDictionary *msg) {
    screen = msg[@"snapshot"] ?: screen;
    if (msg[@"log"]) {
      [console addObject:msg[@"log"]];
      if (!gJSON) {
        Print(msg[@"log"]);
        fflush(stdout);
      }
    }
    if (msg[@"warning"]) {
      [warnings addObject:msg[@"warning"]];
    }
  });

  NSString *value = last[@"result"];
  NSDictionary *recording = last[@"recording"];
  if (recording[@"warning"]) {
    [warnings addObject:recording[@"warning"]];
  }
  int status = value && recording[@"error"] ? kFailed : kOK;
  if (gJSON) {
    NSMutableDictionary *out = [@{ @"console": console, @"warnings": warnings } mutableCopy];
    out[@"snapshot"] = screen;
    out[@"recording"] = recording;
    out[@"sent"] = last[@"sent"];
    if (!value) {
      return FailWith(last[@"exception"] ? Error(last[@"code"], @"%@", last[@"exception"]) : last, out);
    }
    out[@"value"] = [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
    PrintJSON(out);
    return status;
  }
  BOOL printed = console.count > 0;
  if (value.length) {
    Print(value);
    printed = YES;
  }
  if (screen) {
    NSString *heading = last[@"exception"] ? @"Snapshot after the script failed:" : @"Snapshot after the script:";
    Print(printed ? [@"\n" stringByAppendingString:heading] : heading);
    Print(screen);
  }
  fflush(stdout);
  for (NSString *w in warnings) {
    fprintf(stderr, "warning: %s\n", w.UTF8String);
  }
  if (last[@"exception"]) {
    fprintf(stderr, "%s\n", [last[@"exception"] UTF8String]);
    status = [last[@"code"] isEqual:@"timeout"] ? kTimedOut : kFailed;
  } else if (!value) {
    status = FailWith(last, nil);
  }
  if (last[@"sent"]) {
    NSArray *actions = last[@"sent"][@"last"];
    NSUInteger count = [last[@"sent"][@"count"] unsignedIntegerValue];
    NSString *of = count > actions.count ? [NSString stringWithFormat:@", the last %lu of %lu", (unsigned long)actions.count, (unsigned long)count] : @"";
    fprintf(stderr, "Already sent to the app%s: %s\n", of.UTF8String, [actions componentsJoinedByString:@"; "].UTF8String);
  }
  if (recording[@"error"]) {
    fprintf(stderr, "can't record: %s\n", [recording[@"error"] UTF8String]);
  } else if (recording) {
    fprintf(stderr, "recorded %d frames in %.2f s: %s\n", [recording[@"frames"] intValue], [recording[@"seconds"] doubleValue],
            [[[NSArray arrayWithObjects:recording[@"video"] ?: recording[@"sheet"], recording[@"video"] ? recording[@"sheet"] : nil, nil]
                componentsJoinedByString:@", "] UTF8String]);
  }
  return status;
}
const Command EvalCommand = {
  .name = @"eval",
  .does = @"run a script in an app: read the screen, tap, type, expect; --snapshot prints the screen",
  .synopsis = @"[options] <pid | app> [<script> | -]",
  .help = @"Run JavaScript in a running app: prints its console output, then its value; exits 1 if it throws. The script is the argument, the file of -f, or stdin (-).",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"-f, --file", @"<file>", @"file", @"the script is in this file" },
                     { @"--snapshot", nil, @"snapshot", @"then print the screen as text (app.snapshot()) once the UI has settled; it needs no script" },
                     { @"--video", @"<file.mp4>", @"video", @"film the app meanwhile, from the first change or touch on screen to the last" },
                     { @"--sheet", @"<file.png>", @"sheet", @"up to 24 frames of that in one image, each with its time" },
                     { @"--timeout", @"<s>", @"timeout", @"when to end the script (default 60, 0: never); it also ends when skyroom does", kNumber }),
  .least = 1,
  .most = 2,
  .run = Eval,
};
