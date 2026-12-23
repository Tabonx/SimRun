// eval.m — `simrun eval`: a script, run in a running app.
#import "client.h"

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

int Eval(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, @{ @"-p": @"profile", @"--profile": @"profile", @"-f": @"file", @"--file": @"file", @"--timeout": @"timeout",
                      @"--snapshot": @"snapshot" }, @[ @"--snapshot" ], 1, 2, o, rest)) {
    return kUsage;
  }
  if (rest.count == 2 && o[@"file"]) {
    return Usage();
  }
  NSString *source = rest.count == 2 ? rest[1] : nil;
  if (!source) {
    NSString *file = o[@"file"] ?: (isatty(0) ? nil : @"-");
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
  double timeout = o[@"timeout"] ? [o[@"timeout"] doubleValue] : 60;
  NSMutableDictionary *req = [@{ @"action": @"eval", @"instance": rest[0], @"source": source, @"timeout": @(timeout), @"json": @(gJSON) } mutableCopy];
  req[@"profile"] = o[@"profile"];
  req[@"snapshot"] = o[@"snapshot"];

  NSMutableArray *console = [NSMutableArray array], *warnings = [NSMutableArray array];
  __block NSString *screen = nil;   // printed after the outcome
  NSDictionary *last = Ask(req, NO, timeout > 0 ? timeout + 30 : 0, ^(NSDictionary *msg) {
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
  }, nil);

  NSString *value = last[@"result"];
  int status = kOK;
  if (gJSON) {
    NSMutableDictionary *out = [@{ @"console": console, @"warnings": warnings } mutableCopy];
    out[@"snapshot"] = screen;
    if (!value) {
      return FailWith(last[@"exception"] ? Error(last[@"code"], @"%@", last[@"exception"]) : last, out);
    }
    out[@"value"] = [NSJSONSerialization JSONObjectWithData:[value dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
    PrintJSON(out);
    return kOK;
  }
  BOOL printed = console.count > 0;
  if (value.length) {
    Print(value);
    printed = YES;
  }
  fflush(stdout);
  for (NSString *w in warnings) {
    fprintf(stderr, "warning: %s\n", w.UTF8String);
  }
  if (last[@"exception"]) {
    fprintf(stderr, "%s\n", [last[@"exception"] UTF8String]);
    status = [last[@"code"] isEqual:@"timeout"] ? kTimedOut : kFailed;
    printed = YES;
  } else if (!value) {
    status = FailWith(last, nil);
  }
  fflush(stderr);
  if (screen) {
    Print(printed ? @"\nSnapshot after the script:" : @"Snapshot after the script:");
    Print(screen);
  }
  return status;
}
