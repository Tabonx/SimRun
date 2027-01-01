// state.m — an app's data: `skyroom state` saves it under a name and goes back to it (docs/determinism.md), `profiles` lists
// and deletes its containers.
#import "client.h"
#import "running/running.h"

static NSString *ISODate(NSDate *date) {
  return [NSISO8601DateFormatter stringFromDate:date timeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]
                                  formatOptions:NSISO8601DateFormatWithInternetDateTime];
}
static NSDictionary *StateJSON(NSDictionary *s) {
  return @{ @"id": s[@"id"], @"name": s[@"name"], @"profile": s[@"profile"], @"savedAt": ISODate(s[@"savedAt"]) };
}

NSDictionary *StateRequest(NSString *what, NSString *app, NSString *name, NSString *profile) {
  NSMutableDictionary *req = [@{ @"action": @"state", @"do": what } mutableCopy];
  req[@"app"] = app;
  req[@"name"] = name;
  req[@"profile"] = profile;
  return req;
}

static NSDictionary *Asked(NSString *what, NSDictionary *o, NSArray<NSString *> *rest) {
  NSMutableDictionary *req = [StateRequest(what, rest.firstObject, rest.count > 1 ? rest[1] : nil, o[@"profile"]) mutableCopy];
  req[@"simulator"] = rest.count > 2 ? rest[2] : nil;
  return Request(req, YES);
}

static int Report(NSDictionary *state, NSString *done) {
  if (state[@"error"]) {
    return FailWith(state, nil);
  }
  if (gJSON) {
    PrintJSON(StateJSON(state));
  } else {
    Print(done);
  }
  return kOK;
}

static int Save(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *s = Asked(@"save", o, rest);
  return Report(s, [NSString stringWithFormat:@"saved %@'s data (profile %@) as %@", s[@"id"], s[@"profile"], s[@"name"]]);
}
const Command StateSaveCommand = {
  .name = @"state save",
  .does = @"save, restore and delete an app's data",
  .synopsis = @"[options] <app> <name>",
  .help = @"Keep the app's data as it is now under this name: files, preferences, keychain, app groups. It takes no time and no space. "
           "What the app wrote elsewhere, such as in /tmp or through a file panel, isn't in it.",
  .options = OPTIONS({ @"-p, --profile", @"<name>", @"profile", @"the data of this profile" }),
  .least = 2,
  .most = 2,
  .run = Save,
};

static int Restore(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *s = Asked(@"restore", o, rest);
  NSString *done = [NSString stringWithFormat:@"%@'s data (profile %@) is as in %@ again", s[@"id"], s[@"profile"], s[@"name"]];
  if (!o[@"relaunch"] || s[@"error"]) {
    return Report(s, done);
  }
  return s[@"launchID"] ? RelaunchApp(s[@"launchID"], s[@"profile"])
                        : FailWith(Error(@"no_such_app", @"%@, but there is no run in that profile to start again. Start the app with skyroom run --detach -p %@ <its .app>", done, s[@"profile"]), nil);
}
const Command StateRestoreCommand = {
  .name = @"state restore",
  .synopsis = @"[options] <app> <name>",
  .help = @"Make the app's data exactly that again, quitting the app if it runs.",
  .options = OPTIONS({ @"-p, --profile", @"<name>", @"profile", @"the data of this profile" },
                     { @"--relaunch", nil, @"relaunch", @"then run it again as it was" }),
  .least = 2,
  .most = 2,
  .run = Restore,
};

static int Import(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *s = Asked(@"import", o, rest);
  return Report(s, [NSString stringWithFormat:@"saved %@'s data in the simulator as %@", s[@"id"], s[@"name"]]);
}
const Command StateImportCommand = {
  .name = @"state import",
  .synopsis = @"<app> <name> <simulator>",
  .help = @"Keep the data the app has in a booted simulator (its UDID, or booted) as a state here, without its keychain items.",
  .least = 3,
  .most = 3,
  .run = Import,
};

static int ListStates(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *reply = Asked(@"list", o, rest);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  NSMutableArray *states = [NSMutableArray array];
  NSMutableArray *rows = [NSMutableArray arrayWithObject:@[ @"APP", @"STATE", @"PROFILE", @"SAVED" ]];
  for (NSDictionary *s in reply[@"states"]) {
    NSDictionary *state = StateJSON(s);
    [states addObject:state];
    [rows addObject:@[ state[@"id"], state[@"name"], state[@"profile"], state[@"savedAt"] ]];
  }
  if (gJSON) {
    PrintJSON(@{ @"states": states });
  } else if (states.count) {
    PrintTable(rows);
  }
  return kOK;
}
const Command StateListCommand = {
  .name = @"state list",
  .synopsis = @"[options] [<app>]",
  .help = @"The saved states.",
  .options = OPTIONS({ @"-p, --profile", @"<name>", @"profile", @"only those with the data of this profile" }),
  .most = 1,
  .run = ListStates,
};

static int DeleteState(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSDictionary *s = Asked(@"delete", o, rest);
  return Report(s, [NSString stringWithFormat:@"deleted a state of %@ (from profile %@): %@", s[@"id"], s[@"profile"], s[@"name"]]);
}
const Command StateDeleteCommand = {
  .name = @"state delete",
  .synopsis = @"[options] <app> <name>",
  .help = @"Delete a saved state.",
  .options = OPTIONS({ @"-p, --profile", @"<name>", @"profile", @"only if it has the data of this profile" }),
  .least = 2,
  .most = 2,
  .run = DeleteState,
};

// ---------------------------------------------------------------- profiles
static int Profiles(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSMutableDictionary *req = [@{ @"action": @"profiles" } mutableCopy];
  req[@"app"] = rest.firstObject;
  NSDictionary *reply = Request(req, YES);
  if (reply[@"error"]) {
    return FailWith(reply, nil);
  }
  NSMutableArray *apps = [NSMutableArray array];
  for (NSDictionary *a in reply[@"apps"]) {
    NSMutableDictionary *used = [NSMutableDictionary dictionary];
    NSMutableArray *profiles = [NSMutableArray array];
    for (NSString *p in a[@"profiles"]) {
      NSDate *date = a[@"lastUsed"][p];
      used[p] = date ? ISODate(date) : nil;
      [profiles addObject:date ? [NSString stringWithFormat:@"%@ (used %@ ago)", p, SRDescribeDuration(-date.timeIntervalSinceNow)] : p];
    }
    [apps addObject:@{ @"id": a[@"id"], @"profiles": a[@"profiles"], @"lastUsed": used }];
    if (!gJSON) {
      Print([NSString stringWithFormat:@"%@: %@", a[@"id"], profiles.count ? [profiles componentsJoinedByString:@", "] : @"(none)"]);
    }
  }
  if (gJSON) {
    PrintJSON(@{ @"apps": apps });
  }
  return kOK;
}
const Command ProfilesCommand = {
  .name = @"profiles",
  .does = @"the separate data containers of an app; delete them",
  .synopsis = @"[<app>]",
  .help = @"Apps' data containers, their default one and their profiles, and when each was last used.",
  .most = 1,
  .run = Profiles,
};

const Command ProfilesListCommand = {
  .name = @"profiles list",
  .synopsis = @"[<app>]",
  .help = @"The same as skyroom profiles.",
  .most = 1,
  .run = Profiles,
};

static int DeleteProfiles(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSArray *profiles = [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)];
  NSDictionary *reply = Request(@{ @"action": @"profiles", @"app": rest[0], @"delete": profiles }, YES);
  NSArray *deleted = reply[@"deleted"];
  if (reply[@"error"]) {
    return FailWith(reply, deleted ? @{ @"deleted": deleted } : nil);
  }
  if (gJSON) {
    PrintJSON(@{ @"deleted": deleted });
  } else {
    Print([@"deleted " stringByAppendingString:[deleted componentsJoinedByString:@", "]]);
  }
  return kOK;
}
const Command ProfilesDeleteCommand = {
  .name = @"profiles delete",
  .synopsis = @"<app> <profile>...",
  .help = @"Delete these, with all the app's data in them; 'test-*' names several. A profile that only headless runs have used goes by itself after a week.",
  .least = 2,
  .most = kAny,
  .run = DeleteProfiles,
};
