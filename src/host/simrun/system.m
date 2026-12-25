// system.m — what iOS does to an app, as commands: openurl, background, foreground, lock, memory-warning, push,
// notifications, privacy, location, widgets, intents, background-tasks, store, icloud,
// addmedia (docs/system.md).
#import "client.h"

// The operation's outcome: its value ({} if it has none), or an error reply.
NSDictionary *System(NSString *name, NSString *app, NSDictionary *args, NSDictionary *options) {
  id action = args[@"action"], account = [action isEqual:@"sign-in"] ? args[@"value"] : nil;
  if ([name isEqual:@"icloud"] && action && !([action isEqual:@"sign-out"] || ([account isKindOfClass:NSString.class] && [account length]))) {
    return Error(@"usage", @"icloud takes sign-in <account>, or sign-out");
  }
  double timeout = options[@"timeout"] ? [options[@"timeout"] doubleValue] : 60;
  NSMutableDictionary *req = [@{ @"action": @"system", @"instance": app, @"name": name, @"args": args, @"timeout": @(timeout) } mutableCopy];
  req[@"profile"] = options[@"profile"];
  NSDictionary *reply = Ask(req, [@[ @"store", @"icloud" ] containsObject:name], timeout + 60, nil, nil);
  if (reply[@"exception"]) {   // "Error: what is wrong", then where in SimRun's own script
    NSString *text = [reply[@"exception"] componentsSeparatedByString:@"\n"].firstObject;
    return Error([reply[@"code"] isEqual:@"timeout"] ? @"timeout" : @"failed", @"%@", [text hasPrefix:@"Error: "] ? [text substringFromIndex:7] : text);
  }
  if (!reply[@"result"]) {
    return reply;
  }
  id value = [NSJSONSerialization JSONObjectWithData:[reply[@"result"] dataUsingEncoding:NSUTF8StringEncoding] options:NSJSONReadingFragmentsAllowed error:nil];
  return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static NSDictionary *Options(NSDictionary *more) {
  NSMutableDictionary *names = [@{ @"-p": @"profile", @"--profile": @"profile", @"--timeout": @"timeout" } mutableCopy];
  [names addEntriesFromDictionary:more ?: @{}];
  return names;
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

int OpenURL(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 2, 2, o, rest)) {
    return kUsage;
  }
  return Done(System(@"openurl", rest[0], @{ @"url": rest[1] }, o), @"opened");
}

static int Move(NSArray<NSString *> *args, NSString *operation, NSString *done) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 1, 1, o, rest)) {
    return kUsage;
  }
  return Done(System(operation, rest[0], @{}, o), done);
}
int Background(NSArray<NSString *> *args) {
  return Move(args, @"background", @"background");
}
int Foreground(NSArray<NSString *> *args) {   // also `unlock`
  return Move(args, @"foreground", @"foreground");
}
int Lock(NSArray<NSString *> *args) {
  return Move(args, @"lock", @"locked");
}
int MemoryWarning(NSArray<NSString *> *args) {
  return Move(args, @"memory-warning", @"warned");
}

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

int Push(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{ @"--action": @"action", @"--text": @"text", @"--tap": @"tap" }), @[ @"--tap" ], 2, 2, o, rest)) {
    return kUsage;
  }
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

int Notifications(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{ @"--action": @"action", @"--text": @"text" }), nil, 1, 3, o, rest)) {
    return kUsage;
  }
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

int Privacy(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 1, 3, o, rest)) {
    return kUsage;
  }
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

static NSDictionary *Place(NSString *text) {
  NSScanner *s = [NSScanner scannerWithString:text];
  double latitude, longitude;
  return [s scanDouble:&latitude] && [s scanString:@"," intoString:NULL] && [s scanDouble:&longitude] && s.atEnd
      ? @{ @"latitude": @(latitude), @"longitude": @(longitude) } : nil;
}

int Location(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{ @"--speed": @"speed" }), nil, 2, NSUIntegerMax, o, rest)) {
    return kUsage;
  }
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

int Widgets(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{ @"--kind": @"kind", @"--family": @"family", @"--limit": @"limit", @"--dark": @"dark", @"-o": @"output", @"--output": @"output" }),
             @[ @"--dark" ], 1, 1, o, rest)) {
    return kUsage;
  }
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

int Intents(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{}), @[], 1, 1, o, rest)) {
    return kUsage;
  }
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

int Intent(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{ @"--options": @"options" }), @[], 2, NSUIntegerMax, o, rest)) {
    return kUsage;
  }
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

int BackgroundTasks(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(@{ @"--expire-after": @"expireAfter" }), nil, 1, 3, o, rest)) {
    return kUsage;
  }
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

int Store(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 1, 3, o, rest)) {
    return kUsage;
  }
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

int ICloud(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 1, 3, o, rest)) {
    return kUsage;
  }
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

int AddMedia(NSArray<NSString *> *args) {
  NSMutableDictionary *o = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *rest = [NSMutableArray array];
  if (!Parse(args, Options(nil), nil, 2, NSUIntegerMax, o, rest)) {
    return kUsage;
  }
  NSMutableArray *paths = [NSMutableArray array];
  for (NSString *path in [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    [paths addObject:AbsolutePath(path)];
  }
  return Done(System(@"addmedia", rest[0], @{ @"paths": paths }, o), @"added");
}
