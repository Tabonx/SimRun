// system.m — what iOS does to an app, as commands: openurl, background, foreground, lock, memory-warning, push,
// notifications, privacy, location, widgets, intents, background-tasks, store, icloud,
// addmedia, pick (docs/system.md).
#import "client.h"

#define SYSTEM_OPTIONS PROFILE_OPTION, { @"--timeout", @"<s>", @"timeout", @"how long it may take (default 60)", kNumber }

// The operation's outcome: its value ({} if it has none), or an error reply.
NSDictionary *System(NSString *name, NSString *app, NSDictionary *args, NSDictionary *options) {
  id action = args[@"action"], account = [action isEqual:@"sign-in"] ? args[@"value"] : nil;
  if ([name isEqual:@"icloud"] && action && !([action isEqual:@"sign-out"] || ([account isKindOfClass:NSString.class] && [account length]))) {
    return Error(@"usage", @"icloud takes sign-in <account>, or sign-out");
  }
  double timeout = options[@"timeout"] ? [options[@"timeout"] doubleValue] : 60;
  NSMutableDictionary *req = [@{ @"action": @"system", @"instance": app, @"name": name, @"args": args, @"timeout": @(timeout) } mutableCopy];
  req[@"profile"] = options[@"profile"];
  NSDictionary *reply = Ask(req, [@[ @"store", @"icloud" ] containsObject:name], timeout + 60, nil);
  if (reply[@"exception"]) {   // "Error: what is wrong", then where in SkyRoom's own script
    NSString *text = [reply[@"exception"] componentsSeparatedByString:@"\n"].firstObject;
    return Error([reply[@"code"] isEqual:@"timeout"] ? @"timeout" : @"failed", @"%@", [text hasPrefix:@"Error: "] ? [text substringFromIndex:7] : text);
  }
  if (!reply[@"result"]) {
    return reply;
  }
  id value = [NSJSONSerialization JSONObjectWithData:[reply[@"result"] dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
  return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

// Prints what an operation did: with --json its value, or that it did.
int Done(NSDictionary *reply, NSString *what) {
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (gJSON) {
    PrintJSON(reply[@"pid"] ? AppJSON(reply) : reply.count ? reply : @{ what: @YES });
  } else if (reply[@"pid"]) {
    Print([NSString stringWithFormat:@"%@ was launched for it: pid %@", reply[@"title"], reply[@"pid"]]);
  }
  return kOK;
}

static int OpenURL(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Done(System(@"openurl", rest[0], @{ @"url": rest[1] }, o), @"opened");
}
const Command OpenURLCommand = {
  .name = @"openurl",
  .does = @"open a URL in an app",
  .synopsis = @"[options] <pid | app> <url>",
  .help = @"Open a URL in an app: a scheme it declares, or a universal link of an associated domain. An app that has exited is launched for it, as it was run before.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 2,
  .most = 2,
  .run = OpenURL,
};

static int Move(NSString *operation, NSMutableDictionary *o, NSMutableArray<NSString *> *rest, NSString *done) {
  return Done(System(operation, rest[0], @{}, o), done);
}

static int Background(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Move(@"background", o, rest, @"background");
}
static int Foreground(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Move(@"foreground", o, rest, @"foreground");
}
static int Lock(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Move(@"lock", o, rest, @"locked");
}
static int MemoryWarning(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  return Move(@"memory-warning", o, rest, @"warned");
}
const Command BackgroundCommand = {
  .name = @"background",
  .does = @"move an app to the background; also foreground, lock, unlock",
  .synopsis = @"[options] <pid | app>",
  .help = @"Move an app to the background, where iOS suspends it once it has nothing left to do.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 1,
  .run = Background,
};
const Command ForegroundCommand = {
  .name = @"foreground",
  .synopsis = @"[options] <pid | app>",
  .help = @"Move an app back from the background.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 1,
  .run = Foreground,
};

const Command LockCommand = {
  .name = @"lock",
  .synopsis = @"[options] <pid | app>",
  .help = @"Move an app to the background as if the device were locked (protected data).",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 1,
  .run = Lock,
};
const Command UnlockCommand = {
  .name = @"unlock",
  .synopsis = @"[options] <pid | app>",
  .help = @"Move an app back, with the device unlocked.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 1,
  .run = Foreground,
};
const Command MemoryWarningCommand = {
  .name = @"memory-warning",
  .does = @"send an app a memory warning",
  .synopsis = @"[options] <pid | app>",
  .help = @"Have an app get a memory warning.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 1,
  .run = MemoryWarning,
};

// ---- notifications

static NSString *Titled(NSDictionary *n) {
  NSMutableArray *parts = [NSMutableArray array];
  for (NSString *key in @[ @"title", @"subtitle", @"body" ]) {
    if (n[key]) {
      [parts addObject:n[key]];
    }
  }
  return [parts componentsJoinedByString:@" | "];
}

static int Push(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSData *data = [rest[1] isEqual:@"-"] ? [NSFileHandle.fileHandleWithStandardInput readDataToEndOfFile] : [NSData dataWithContentsOfFile:rest[1]];
  NSError *error = nil;
  id payload = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
  if (![payload isKindOfClass:NSDictionary.class]) {
    return Fail(@"%@: %@", rest[1], !data ? @"can't be read" : error ? error.userInfo[NSDebugDescriptionErrorKey] ?: error.localizedDescription : @"not a JSON object");
  }
  NSMutableDictionary *a = [@{ @"payload": payload } mutableCopy];
  a[@"tap"] = o[@"tap"] || o[@"action"] || o[@"text"] ? @YES : nil;
  a[@"action"] = o[@"action"];
  a[@"text"] = o[@"text"];
  NSDictionary *reply = System(@"push", rest[0], a, o);
  if (reply[@"error"] || gJSON || reply[@"pid"]) {
    return Done(reply, @"pushed");
  }
  Print(reply[@"id"]);
  if (reply[@"presented"]) {
    Print([NSString stringWithFormat:@"the app, in front, shows it as: %@", [reply[@"presented"] count] ? [reply[@"presented"] componentsJoinedByString:@", "] : @"nothing"]);
  }
  if (reply[@"fetch"]) {
    Print([NSString stringWithFormat:@"fetching for it: %@", reply[@"fetch"]]);
  }
  if (reply[@"note"]) {
    Print(reply[@"note"]);
  }
  return kOK;
}
const Command PushCommand = {
  .name = @"push",
  .does = @"push a notification to an app",
  .synopsis = @"[options] <pid | app> <payload.json | ->",
  .help = @"Push a notification to an app, the payload an { \"aps\": … } as a server sends it.",
  .options = OPTIONS(SYSTEM_OPTIONS,
                     { @"--tap", nil, @"tap", @"and tap it, which launches an app that has exited" },
                     { @"--action", @"<id>", @"action", @"tap this action of it" },
                     { @"--text", @"<reply>", @"text", @"tap it with this reply" }),
  .least = 2,
  .most = 2,
  .run = Push,
};

static int Notifications(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSString *verb = rest.count > 1 ? rest[1] : nil;
  if (verb && ![@[ @"tap", @"deliver", @"clear" ] containsObject:verb]) {
    return FailWith(Error(@"usage", @"notifications: %@ isn't tap, deliver or clear", verb), nil);
  }
  NSMutableDictionary *a = [NSMutableDictionary dictionary];
  a[@"id"] = rest.count > 2 ? rest[2] : nil;
  a[@"action"] = o[@"action"];
  a[@"text"] = o[@"text"];
  NSDictionary *reply = System(verb ? [@"notifications-" stringByAppendingString:verb] : @"notifications", rest[0], a, o);
  if (reply[@"error"] || gJSON || verb) {
    return Done(reply, verb);
  }
  Print([NSString stringWithFormat:@"notifications are %@, badge %@", [reply[@"permission"] isEqual:@"not asked"] ? @"not asked for yet" : reply[@"permission"], reply[@"badge"]]);
  NSMutableArray *rows = [NSMutableArray array];
  for (NSString *kind in @[ @"pending", @"delivered" ]) {
    for (NSDictionary *n in reply[kind]) {
      [rows addObject:@[ kind, n[@"next"] ?: n[@"date"] ?: @"-", n[@"id"], Titled(n) ]];
    }
  }
  if (rows.count) {
    [rows insertObject:@[ @"STATE", @"TIME", @"ID", @"CONTENT" ] atIndex:0];
    PrintTable(rows);
  }
  return kOK;
}
const Command NotificationsCommand = {
  .name = @"notifications",
  .does = @"what an app has scheduled and got; tap one",
  .synopsis = @"[options] <pid | app> [tap [<id>] | deliver <id> | clear]",
  .help = @"The notifications an app has scheduled and got; or tap one (default: the latest), have a scheduled one arrive now, or forget them all.",
  .options = OPTIONS(SYSTEM_OPTIONS,
                     { @"--action", @"<id>", @"action", @"with tap: choose this action of it" },
                     { @"--text", @"<reply>", @"text", @"with tap: reply this to it" }),
  .least = 1,
  .most = 3,
  .run = Notifications,
};

static int Privacy(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *a = [NSMutableDictionary dictionary];
  a[@"action"] = rest.count > 1 ? rest[1] : nil;
  a[@"service"] = rest.count > 2 ? rest[2] : nil;
  if (rest.count == 2) {
    return FailWith(Error(@"usage", @"privacy: %@ what? A service, or all", rest[1]), nil);
  }
  NSDictionary *reply = System(@"privacy", rest[0], a, o);
  if (reply[@"error"] || gJSON) {
    return Done(reply, @"changed");
  }
  NSMutableArray *rows = [NSMutableArray array];
  for (NSString *service in [reply.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
    [rows addObject:@[ service, reply[service] ]];
  }
  PrintTable(rows);
  return kOK;
}
const Command PrivacyCommand = {
  .name = @"privacy",
  .does = @"an app's permissions",
  .synopsis = @"[options] <pid | app> [grant | revoke | reset <service | all>]",
  .help = @"An app's permissions, or change one: notifications, camera, microphone, location, location-always, contacts, photos, photos-add, calendar, reminders. An app that asks is allowed, unless revoked.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 3,
  .run = Privacy,
};

static NSDictionary *Place(NSString *text) {
  NSScanner *s = [NSScanner scannerWithString:text];
  double latitude, longitude;
  return [s scanDouble:&latitude] && [s scanString:@"," intoString:NULL] && [s scanDouble:&longitude] && s.atEnd
      ? @{ @"latitude": @(latitude), @"longitude": @(longitude) } : nil;
}

static int Location(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSString *verb = rest[1];
  NSMutableArray *places = [NSMutableArray array];
  for (NSString *text in [rest subarrayWithRange:NSMakeRange(2, rest.count - 2)]) {
    NSDictionary *place = Place(text);
    if (!place) {
      return FailWith(Error(@"usage", @"location: %@ isn't a latitude and longitude, as in 50.0875,14.4213", text), nil);
    }
    [places addObject:place];
  }
  if ([verb isEqual:@"clear"] && !places.count) {
    return Done(System(@"location", rest[0], @{}, o), @"cleared");
  }
  if ([verb isEqual:@"set"] && places.count == 1) {
    return Done(System(@"location", rest[0], places[0], o), @"set");
  }
  if ([verb isEqual:@"start"] && places.count > 1) {
    double speed = o[@"speed"] ? [o[@"speed"] doubleValue] : 20;
    return speed > 0 ? Done(System(@"location", rest[0], @{ @"route": places, @"speed": @(speed) }, o), @"started")
                     : FailWith(Error(@"usage", @"location: --speed has to be above 0"), nil);
  }
  return FailWith(Error(@"usage", @"location: set takes a place, start two or more, clear none"), nil);
}
const Command LocationCommand = {
  .name = @"location",
  .does = @"where the device is",
  .synopsis = @"[options] <pid | app> set <lat,lon> | start <lat,lon> <lat,lon>... | clear",
  .help = @"Where the device is, for every app that runs: at a place, or moving along a route, as an app that may know it is told.",
  .options = OPTIONS(SYSTEM_OPTIONS,
                     { @"--speed", @"<m/s>", @"speed", @"with start (default 20)", kNumber }),
  .least = 2,
  .most = kAny,
  .run = Location,
};

static int Widgets(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *a = [NSMutableDictionary dictionary];
  a[@"kind"] = o[@"kind"];
  NSError *error = nil;
  if (o[@"output"]) {
    a[@"directory"] = AbsolutePath(o[@"output"]);
    if (![NSFileManager.defaultManager createDirectoryAtPath:a[@"directory"] withIntermediateDirectories:YES attributes:nil error:&error]) {
      return Fail(@"cannot make %@: %@", o[@"output"], error.localizedDescription);
    }
  } else if (o[@"family"] || o[@"limit"] || o[@"dark"]) {
    return FailWith(Error(@"usage", @"widgets: -o <directory> says where to draw them"), nil);
  }
  if (o[@"limit"] && [o[@"limit"] integerValue] < 1) {
    return FailWith(Error(@"usage", @"widgets: --limit has to be above 0"), nil);
  }
  a[@"family"] = o[@"family"];
  a[@"limit"] = o[@"limit"] ? @([o[@"limit"] integerValue]) : nil;
  a[@"dark"] = o[@"dark"] ? @YES : nil;
  NSDictionary *reply = System(@"widgets", rest[0], a, o);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  int status = kOK;
  NSMutableArray *rows = [NSMutableArray array];
  for (NSDictionary *widget in reply[@"widgets"]) {
    if (!o[@"output"]) {
      [rows addObject:@[ widget[@"kind"], widget[@"name"] ?: @"-", [widget[@"families"] componentsJoinedByString:@", "] ]];
    }
    for (NSDictionary *timeline in widget[@"timelines"]) {
      for (NSDictionary *entry in timeline[@"entries"]) {
        [rows addObject:@[ widget[@"kind"], timeline[@"family"], entry[@"date"], entry[@"path"] ]];
      }
      if (timeline[@"error"]) {
        [rows addObject:@[ widget[@"kind"], timeline[@"family"], @"-", timeline[@"error"] ]];
        status = kFailed;
      }
    }
  }
  if (gJSON) {
    PrintJSON(reply);
    return status;
  }
  [rows insertObject:o[@"output"] ? @[ @"KIND", @"FAMILY", @"FROM", @"IMAGE" ] : @[ @"KIND", @"NAME", @"FAMILIES" ] atIndex:0];
  PrintTable(rows);
  return status;
}
const Command WidgetsCommand = {
  .name = @"widgets",
  .does = @"an app's widgets; draw their timelines",
  .synopsis = @"[options] <pid | app>",
  .help = @"The widgets of an app.",
  .options = OPTIONS(SYSTEM_OPTIONS,
                     { @"--kind", @"<kind>", @"kind", @"only this one" },
                     { @"-o, --output", @"<directory>", @"output", @"draw their timelines, each entry into a PNG" },
                     { @"--family", @"<family>", @"family", @"with -o: small, medium, large, circular, rectangular or inline" },
                     { @"--limit", @"<n>", @"limit", @"with -o: only the first <n> entries", kNumber },
                     { @"--dark", nil, @"dark", @"with -o: in the dark appearance" }),
  .least = 1,
  .most = 1,
  .run = Widgets,
};

static int Intents(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *reply = System(@"intents", rest[0], @{}, o);
  if (reply[@"error"] || gJSON) {
    return Done(reply, @"listed");
  }
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"NAME", @"TITLE", @"PARAMETERS" ]];
  for (NSDictionary *intent in reply[@"intents"]) {
    NSMutableArray *parameters = [NSMutableArray array];
    for (NSDictionary *p in intent[@"parameters"]) {
      [parameters addObject:[NSString stringWithFormat:@"%@%@: %@", p[@"name"], [p[@"optional"] boolValue] ? @"?" : @"", p[@"type"]]];
    }
    [rows addObject:@[ intent[@"name"], intent[@"title"], parameters.count ? [parameters componentsJoinedByString:@", "] : @"-" ]];
  }
  PrintTable(rows);
  return kOK;
}
const Command IntentsCommand = {
  .name = @"intents",
  .does = @"an app's App Intents",
  .synopsis = @"[options] <pid | app>",
  .help = @"The App Intents of an app, with their parameters.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 1,
  .run = Intents,
};

static int Intent(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
  for (NSString *argument in [rest subarrayWithRange:NSMakeRange(2, rest.count - 2)]) {
    NSRange equals = [argument rangeOfString:@"="];
    if (equals.location == NSNotFound || !equals.location) {
      return FailWith(Error(@"usage", @"intent: %@ isn't <parameter>=<value>", argument), nil);
    }
    parameters[[argument substringToIndex:equals.location]] = [argument substringFromIndex:NSMaxRange(equals)];
  }
  NSMutableDictionary *a = [@{ @"name": rest[1], @"parameters": parameters } mutableCopy];
  if (o[@"options"]) {
    NSRange equals = [o[@"options"] rangeOfString:@"="];
    a[@"parameter"] = equals.length ? [o[@"options"] substringToIndex:equals.location] : o[@"options"];
    a[@"text"] = equals.length ? [o[@"options"] substringFromIndex:NSMaxRange(equals)] : nil;
    NSDictionary *reply = System(@"intent-options", rest[0], a, o);
    if (reply[@"error"] || gJSON) {
      return Done(reply, @"listed");
    }
    NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"VALUE", @"TITLE", @"SUBTITLE" ]];
    for (NSDictionary *option in reply[@"options"]) {
      [rows addObject:@[ [option[@"value"] description] ?: @"-", option[@"title"] ?: @"-", option[@"subtitle"] ?: @"-" ]];
    }
    PrintTable(rows);
    return kOK;
  }
  NSDictionary *reply = System(@"intent", rest[0], a, o);
  if (!reply[@"error"] && !gJSON && reply.count) {
    PrintJSON(reply);
    return kOK;
  }
  return Done(reply, @"performed");
}
const Command IntentCommand = {
  .name = @"intent",
  .does = @"perform an App Intent",
  .synopsis = @"[options] <pid | app> <name> [<parameter>=<value>...]",
  .help = @"Perform one as Shortcuts would, and print what it returns and says. A date is ISO 8601, an entity its id or a text that finds only it, a list JSON.",
  .options = OPTIONS(SYSTEM_OPTIONS,
                     { @"--options", @"<parameter>[=<text>]", @"options", @"only list what the parameter's picker shows, or finds for a text" }),
  .least = 2,
  .most = kAny,
  .run = Intent,
};

static int BackgroundTasks(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  if (rest.count == 3 && [rest[1] isEqualToString:@"run"]) {
    if (o[@"expireAfter"] && [o[@"expireAfter"] doubleValue] <= 0) {
      return FailWith(Error(@"usage", @"background-tasks: --expire-after has to be above 0"), nil);
    }
    NSMutableDictionary *a = [@{ @"id": rest[2] } mutableCopy];
    a[@"expireAfter"] = o[@"expireAfter"] ? @([o[@"expireAfter"] doubleValue]) : nil;
    NSDictionary *reply = System(@"background-tasks-run", rest[0], a, o);
    if (!reply[@"error"] && !gJSON) {
      Print([NSString stringWithFormat:@"%@ after %.1f s%@", [reply[@"success"] boolValue] ? @"completed" : @"failed", [reply[@"seconds"] doubleValue],
                                       [reply[@"expired"] boolValue] ? @", expired" : @""]);
      return kOK;
    }
    return Done(reply, @"run");
  }
  if (rest.count != 1 || o[@"expireAfter"]) {
    return FailWith(Error(@"usage", @"background-tasks: run takes the id of a task"), nil);
  }
  NSDictionary *reply = System(@"background-tasks", rest[0], @{}, o);
  if (reply[@"error"] || gJSON) {
    return Done(reply, @"listed");
  }
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"ID", @"KIND", @"NOT BEFORE" ]];
  for (NSDictionary *task in reply[@"tasks"]) {
    [rows addObject:@[ task[@"id"], task[@"kind"], task[@"earliest"] ?: @"-" ]];
  }
  PrintTable(rows);
  return kOK;
}
const Command BackgroundTasksCommand = {
  .name = @"background-tasks",
  .does = @"an app's BGTaskScheduler requests; run one",
  .synopsis = @"[options] <pid | app> [run <id>]",
  .help = @"The requests an app has submitted to BGTaskScheduler, or run one now and wait for it to end.",
  .options = OPTIONS(SYSTEM_OPTIONS,
                     { @"--expire-after", @"<s>", @"expireAfter", @"with run (default 30)", kNumber }),
  .least = 1,
  .most = 3,
  .run = BackgroundTasks,
};

static int Store(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSString *action = rest.count > 1 ? rest[1] : nil;
  if (action && rest.count != ([@[ @"off", @"clear" ] containsObject:action] ? 2 : 3)) {
    return FailWith(Error(@"usage", @"store: %@ %@", action, rest.count == 2 ? @"what?" : @"takes nothing"), nil);
  }
  NSMutableDictionary *a = [NSMutableDictionary dictionary];
  a[@"action"] = action;
  if (rest.count == 3) {
    a[@"value"] = [action isEqualToString:@"use"] ? AbsolutePath(rest[2]) : rest[2];
  }
  NSDictionary *reply = System(@"store", rest[0], a, o);
  if (reply[@"error"] || gJSON || !reply[@"products"]) {
    return Done(reply, @"off");
  }
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"PRODUCT", @"TYPE", @"PRICE", @"NAME" ]];
  for (NSDictionary *p in reply[@"products"]) {
    [rows addObject:@[ p[@"id"], p[@"type"], p[@"price"], p[@"name"] ]];
  }
  PrintTable(rows);
  if ([reply[@"transactions"] count]) {
    Print(@"");
    rows = [NSMutableArray arrayWithObject:@[ @"TRANSACTION", @"PRODUCT", @"PURCHASED", @"STATE" ]];
    for (NSDictionary *t in reply[@"transactions"]) {
      NSString *state = t[@"refunded"] ? [@"refunded " stringByAppendingString:t[@"refunded"]] : t[@"pending"] ? @"waits for approval"
                      : t[@"expires"] ? [@"expires " stringByAppendingString:t[@"expires"]] : @"-";
      [rows addObject:@[ [t[@"id"] stringValue], t[@"product"], t[@"purchased"] ?: @"-", state ]];
    }
    PrintTable(rows);
  }
  return kOK;
}
const Command StoreCommand = {
  .name = @"store",
  .does = @"test purchases",
  .synopsis = @"[options] <pid | app> [<action> [<value>]]",
  .help = @"Test purchases. Without an action: products and transactions. Each profile has its own; the app needn't run. An app that Xcode built from a project sells what its scheme's StoreKit file says, unless you chose here.\n"
           @"  use <file.storekit>          have the app sell what this StoreKit file of Xcode says\n"
           @"  off                          until then\n"
           @"  clear                        forget the transactions\n"
           @"  buy, expire, renew, refund, approve, decline <product | transaction>\n"
           @"                               do what a customer or the App Store would\n"
           @"  ask-to-buy <on | off>        whether a purchase waits for approval\n"
           @"  fail <on | cancel | off>     whether purchases fail, or are cancelled",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 3,
  .run = Store,
};

static int ICloud(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *a = [NSMutableDictionary dictionary];
  a[@"action"] = rest.count > 1 ? rest[1] : nil;
  a[@"value"] = rest.count > 2 ? rest[2] : nil;
  NSDictionary *reply = System(@"icloud", rest[0], a, o);
  if (!reply[@"error"] && !gJSON) {
    Print(reply[@"account"] ? [@"signed in as " stringByAppendingString:reply[@"account"]] : @"signed out");
    return kOK;
  }
  return Done(reply, @"signedOut");
}
const Command ICloudCommand = {
  .name = @"icloud",
  .does = @"sign a profile in to an account of the key-value store",
  .synopsis = @"[options] <pid | app> [sign-in <account> | sign-out]",
  .help = @"Profiles signed in to one account, any name, share NSUbiquitousKeyValueStore as devices of one iCloud account do. Each starts signed out; the app needn't run.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 1,
  .most = 3,
  .run = ICloud,
};

static int AddMedia(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableArray *paths = [NSMutableArray array];
  for (NSString *path in [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    [paths addObject:AbsolutePath(path)];
  }
  return Done(System(@"addmedia", rest[0], @{ @"paths": paths }, o), @"added");
}
const Command AddMediaCommand = {
  .name = @"addmedia",
  .does = @"add photos, videos and contacts",
  .synopsis = @"[options] <pid | app> <file>...",
  .help = @"Put images, videos and contacts (.vcf) in the photo library and the contacts, which all apps share.",
  .options = OPTIONS(SYSTEM_OPTIONS),
  .least = 2,
  .most = kAny,
  .run = AddMedia,
};

static int Pick(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  BOOL cancel = [o[@"cancel"] isEqual:@YES];
  if (cancel && rest.count > 1) {
    return Usage();
  }
  double timeout = o[@"timeout"] ? [o[@"timeout"] doubleValue] : 10;
  NSMutableDictionary *req = About(@"pick", rest[0], o);
  req[@"timeout"] = @(timeout);
  req[@"cancel"] = o[@"cancel"];
  NSMutableArray *paths = [NSMutableArray array];
  for (NSString *p in [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    [paths addObject:AbsolutePath(p)];
  }
  if (paths.count) {
    req[@"paths"] = paths;
  }
  NSDictionary *reply = Ask(req, NO, timeout + 30, nil);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  if (paths.count || cancel) {
    if (gJSON) {
      PrintJSON(@{ @"chosen": reply[@"chosen"] ?: @[], @"cancelled": @(cancel) });
      return kOK;
    }
    for (NSString *p in reply[@"chosen"]) {
      Print(p);
    }
    if (cancel) {
      Print(@"cancelled");
    }
    return kOK;
  }
  NSDictionary *picker = reply[@"picker"];
  if (gJSON) {
    PrintJSON(@{ @"picker": picker ?: NSNull.null });
  } else {
    Print(picker ? [NSString stringWithFormat:@"%@ has a file picker open: it %@", rest[0], picker[@"description"]]
                 : [NSString stringWithFormat:@"%@ has no file picker open", rest[0]]);
  }
  return picker ? kOK : kFailed;
}
const Command PickCommand = {
  .name = @"pick",
  .does = @"answer an app's file picker",
  .synopsis = @"[options] <pid | app> [<path>...]",
  .help = @"Answer the app's file picker as if these were chosen (a save picker: the file to write, or a folder to write into): the picker open now, else the next one within --timeout. Without paths: what the open one asks for.",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"--timeout", @"<s>", @"timeout", @"(default 10)", kNumber },
                     { @"--cancel", nil, @"cancel", @"cancel it" }),
  .least = 1,
  .most = kAny,
  .run = Pick,
};
