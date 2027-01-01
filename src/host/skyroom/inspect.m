// inspect.m — looking at a running app from outside: `skyroom screenshot`, `inspect` (docs/inspect.md) and `webinspector`.
#import "client.h"
#import "diff.h"

static void WarnOfMotion(NSDictionary *reply, NSString *what) {
  if ([reply[@"moving"] boolValue]) {
    fprintf(stderr, "warning: the screen hadn't come to rest when %s\n", what.UTF8String);
  }
}

static int Screenshot(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *req = About(@"screenshot", rest[0], o);
  if (o[@"scale"] && [o[@"scale"] doubleValue] <= 0) {
    return FailWith(Error(@"usage", @"--scale takes the pixels per point, such as 1"), nil);
  }
  CGRect clip;
  if (o[@"clip"] && !SRReadArea(o[@"clip"], &clip)) {
    return FailWith(Error(@"usage", @"--clip takes x,y,width,height in points"), nil);
  }
  req[@"clip"] = o[@"clip"] ? NSStringFromRect(clip) : nil;
  req[@"now"] = o[@"now"];
  req[@"scale"] = o[@"scale"] ? @([o[@"scale"] doubleValue]) : nil;
  NSDictionary *reply = Request(req, NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  NSData *png = reply[@"png"];
  NSString *out = o[@"output"] ?: rest.count > 1 ? rest[1] : nil;
  if (!out) {
    NSString *name = [rest[0] stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    if ([name rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound) {
      name = [@"pid-" stringByAppendingString:name];
    }
    out = [NSString stringWithFormat:@"%@%@.png", name, o[@"profile"] ? [@"-" stringByAppendingString:o[@"profile"]] : @""];
  }
  NSError *e = nil;
  if (![png writeToFile:out options:NSDataWritingAtomic error:&e]) {
    return Fail(@"cannot write %@: %@", out, e.localizedDescription);
  }
  if (gJSON) {
    NSMutableDictionary *said = [@{ @"path": AbsolutePath(out) } mutableCopy];
    said[@"moving"] = reply[@"moving"];
    PrintJSON(said);
  } else {
    Print(out);
    WarnOfMotion(reply, @"the picture was taken");
  }
  return kOK;
}
const Command ScreenshotCommand = {
  .name = @"screenshot",
  .does = @"save the screen of an app",
  .synopsis = @"[options] <pid | app>",
  .help = @"Save a running app's screen once nothing moves on it, after 2 s at the latest.",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"--scale", @"<pixels per point>", @"scale", @"at 1 it costs an agent least, and a pixel is where app.tap(x, y) points", kNumber },
                     { @"--clip", @"<x,y,width,height>", @"clip", @"only this part of the screen, in points" },
                     { @"-o, --output", @"<file.png>", @"output", @"(default: ./<app>.png)" },
                     { @"--now", nil, @"now", @"as it is, moving or not" }),
  .least = 1,
  .most = 2,
  .run = Screenshot,
};

// The tree SkyRoom follows beside one it has just read.
static int Compare(NSString *live, NSString *fresh) {
  BOOL same = [live isEqualToString:fresh];
  NSUInteger n = [fresh componentsSeparatedByString:@"\n"].count - 1;
  if (gJSON) {
    PrintJSON(same ? @{ @"matches": @YES, @"layerCount": @(n) } : @{ @"matches": @NO, @"layerCount": @(n), @"live": live, @"fresh": fresh });
    return same ? kOK : kFailed;
  }
  if (same) {
    Print([NSString stringWithFormat:@"the live copy matches a fresh one (%lu layers)", (unsigned long)n]);
    return kOK;
  }
  NSString *dir = NSTemporaryDirectory();
  NSString *f1 = [dir stringByAppendingPathComponent:@"skyroom-inspect-live.txt"], *f2 = [dir stringByAppendingPathComponent:@"skyroom-inspect-fresh.txt"];
  [live writeToFile:f1 atomically:YES encoding:NSUTF8StringEncoding error:nil];
  [fresh writeToFile:f2 atomically:YES encoding:NSUTF8StringEncoding error:nil];
  Print(@"the live copy differs from a fresh one:");
  fflush(stdout);
  NSTask *diff = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/diff" arguments:@[ @"-u", f1, f2 ]];
  [diff waitUntilExit];
  return kFailed;
}

static int PrintTree(NSDictionary *message, NSString *png) {
  if (gJSON) {
    NSMutableDictionary *found = [@{ @"layers": message[@"layers"] ?: @[] } mutableCopy];
    found[@"elements"] = message[@"elements"];
    found[@"moving"] = message[@"moving"];
    PrintJSON(found);
  } else {
    fputs([message[@"tree"] UTF8String], stdout);
    WarnOfMotion(message, @"its colors were measured");
  }
  fflush(stdout);
  if (png) {
    if (![message[@"png"] writeToFile:png atomically:YES]) {
      return Fail(@"cannot write %@", png);
    }
    fprintf(stderr, "saved %s\n", png.UTF8String);
  }
  return kOK;
}

// { id, key, value } of --set <id> <key>=<json>, with no value to undo it.
static NSDictionary *Change(NSArray<NSString *> *pair, NSDictionary **problem) {
  NSString *assign = pair[1];
  NSRange eq = [assign rangeOfString:@"="];
  if (eq.location == NSNotFound || !pair[0].integerValue) {
    *problem = Error(@"usage", @"--set takes the id of a layer and <key>=<json>");
    return nil;
  }
  NSString *json = [assign substringFromIndex:NSMaxRange(eq)];
  NSMutableDictionary *change = [@{ @"id": @(pair[0].integerValue), @"key": [assign substringToIndex:eq.location] } mutableCopy];
  if (json.length) {
    change[@"value"] = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:NULL];
    if (!change[@"value"]) {
      *problem = Error(@"usage", @"--set: %@ isn't JSON (a number, true/false, [r, g, b, a], [x, y]…)", json);
    }
  }
  return change;
}

static int Inspect(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  BOOL watch = o[@"watch"] != nil, check = o[@"check"] != nil;
  NSString *png = o[@"png"], *at = o[@"at"];
  if ((check && (watch || png)) || (o[@"3d"] && !png) || (o[@"set"] && (watch || check || png)) || (at && (watch || check || o[@"set"]))) {
    return Usage();
  }
  if (at && [at rangeOfString:@"^[0-9.]+,[0-9.]+$" options:NSRegularExpressionSearch].location == NSNotFound) {
    return FailWith(Error(@"usage", @"--at: %@ isn't a point such as 200,300", at), nil);
  }
  if (o[@"set"]) {
    NSDictionary *problem = nil, *change = Change(o[@"set"], &problem);
    return problem ? FailWith(problem, nil) : Done(System(@"layer", rest[0], change, o), @"set");
  }
  NSMutableDictionary *req = About(@"inspect", rest[0], o);
  req[@"watch"] = o[@"watch"];
  req[@"check"] = o[@"check"];
  req[@"3d"] = o[@"3d"];
  req[@"png"] = png ? @YES : nil;
  req[@"layers"] = gJSON ? @YES : nil;
  req[@"at"] = [[at componentsSeparatedByString:@","] valueForKey:@"doubleValue"];
  __block int status = kOK;
  NSDictionary *last = Converse(req, NO, 0, NULL, ^BOOL(NSDictionary *message) {
    if (message[@"tree"]) {
      status = check ? Compare(message[@"before"] ?: @"", message[@"tree"]) : PrintTree(message, png);
      return watch && status == kOK;
    }
    if (message[@"changes"]) {
      if (gJSON) {
        PrintJSON(@{ @"changes": message[@"changes"] });
      } else {
        Print(message[@"changes"]);
      }
      fflush(stdout);
    }
    return !ferror(stdout);   // nobody reads it any more
  });
  if (last[@"error"]) {
    return FailWith(last, nil);
  }
  return last || watch ? status : Fail(@"lost connection to SkyRoom");
}
const Command InspectCommand = {
  .name = @"inspect",
  .does = @"the layer tree of an app",
  .synopsis = @"[options] <pid | app>",
  .help = @"Print the app's layer tree as SkyRoom copies it (View > Show Layers shows it).",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"--watch", nil, @"watch", @"then a line per update until Ctrl-C" },
                     { @"--at", @"<x>,<y>", @"at", @"the layers at this point, front to back, clear ones last, with the colors and contrast of a text as seen, and the elements there, covered ones too, once nothing moves" },
                     { @"--png", @"<file>", @"png", @"save the copy as drawn on the Mac" },
                     { @"--3d", nil, @"3d", @"with --png: spread out in depth, as its 3D view" },
                     { @"--check", nil, @"check", @"compare the live copy with a fresh one (exits 1 if they differ)" },
                     { @"--set", @"<id> <key>=<json>", @"set", @"change a layer (hidden, opacity, masksToBounds, backgroundColor, borderWidth, borderColor, cornerRadius, position, size), e.g. --set 21 'backgroundColor=[1,0,0,1]'", kPair }),
  .least = 1,
  .most = 1,
  .run = Inspect,
};
static BOOL Listens(NSString *socketPath) {
  struct sockaddr_un address;
  if (skyroomd_socket_addr(socketPath.UTF8String, &address)) {
    return NO;
  }
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  BOOL listens = connect(fd, (struct sockaddr *)&address, sizeof address) == 0;
  close(fd);
  return listens;
}

static int WebInspector(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *reply = Request(About(@"webinspector", rest[0], o), NO);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  for (int i = 0; !Listens(reply[@"socket"]); i++) {
    if (i == 100) {
      return Fail(@"The web inspector doesn't listen at %@", reply[@"socket"]);
    }
    usleep(100000);
  }
  if (gJSON) {
    PrintJSON(@{ @"socket": reply[@"socket"] });
  } else {
    Print(reply[@"socket"]);
  }
  return kOK;
}
const Command WebInspectorCommand = {
  .name = @"webinspector",
  .does = @"the socket for WebKit's inspectors",
  .synopsis = @"[options] <pid | app>",
  .help = @"Let WebKit's inspectors at the app's web views (those it makes inspectable): prints the socket, as ios_webkit_debug_proxy -s unix:<socket> takes it.",
  .options = OPTIONS(PROFILE_OPTION),
  .least = 1,
  .most = 1,
  .run = WebInspector,
};
