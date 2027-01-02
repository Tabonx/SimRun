// state.m — `skyroom state`: an app's data as it is now under a name, and back (server.h, docs/determinism.md). A state is
// a directory, <data>/States/<bundle ID>/<name>, of APFS clones, which take no time and no space until something changes:
//
//   Info.plist                     savedAt, profile
//   Container/                     the app's data container: files, preferences, cookies, web data
//   iOS/Groups/<UUID>/             the app group containers it made
//   iOS/Keychain.plist             the keychain items it added
// The last two are apart from the container for every profile, so that a state fits all of them. A macOS app has all its data in
// the container.
#import "server.h"
#import "closed/closed.h"
#include <libproc.h>
#include <sys/clonefile.h>
#include "keychain.h"
#import "running/running.h"

static BOOL Clone(NSString *from, NSString *to) {
  [NSFileManager.defaultManager createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  return clonefile(from.fileSystemRepresentation, to.fileSystemRepresentation, CLONE_NOFOLLOW) == 0;
}

// To a process and the programs it has started.
static void Signal(pid_t pid, int signal) {
  kill(pid, signal);
  pid_t started[256];
  int count = proc_listchildpids(pid, started, sizeof started);
  for (int i = 0; i < count && i < (int)(sizeof started / sizeof *started); i++) {
    Signal(started[i], signal);
  }
}
static void SignalApp(SRSession *app, int signal) {
  Signal(app.pid, signal);
  for (NSNumber *helper in app.helpers) {
    Signal(helper.intValue, signal);
  }
}

// An empty directory for a state to be put together in.
static NSString *NewState(void) {
  NSString *new = [SRStatesOf(@".new") stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [NSFileManager.defaultManager createDirectoryAtPath:new withIntermediateDirectories:YES attributes:nil error:nil];
  return new;
}

static NSString *Save(NSString *ident, NSString *profile, NSString *to) {
  NSString *problem = SRProblemWithMakers(ident, profile);
  if (problem) {
    return problem;
  }
  if (!Clone([SREnvironment containerPathForIdentifier:ident profile:profile], [to stringByAppendingPathComponent:@"Container"])) {
    return [NSString stringWithFormat:@"Can't clone the app's container: %s", strerror(errno)];
  }
  if ([ident hasPrefix:SR_MAC_IDENTIFIER]) {
    return nil;
  }
  if (!SRDiscard([to stringByAppendingPathComponent:@"Container/Library/SkyRoom/Shared"])) {
    return [NSString stringWithFormat:@"Can't leave the app groups out of its container: %s", strerror(errno)];
  }
  NSSet *makers = SRMakersFor(ident, profile);
  NSString *shared = [SREnvironment sharedDirectoryForIdentifier:ident profile:profile];
  NSString *part = [to stringByAppendingPathComponent:SRStatePart];
  [NSFileManager.defaultManager createDirectoryAtPath:part withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *groups = [shared stringByAppendingPathComponent:SRAppGroupsFolder];
  for (NSString *name in SRAppGroupsIn(groups, makers).allValues) {
    if (!Clone([groups stringByAppendingPathComponent:name], [[part stringByAppendingPathComponent:@"Groups"] stringByAppendingPathComponent:name])) {
      return [NSString stringWithFormat:@"Can't clone an app group's container: %s", strerror(errno)];
    }
  }
  __block NSArray *items = nil;
  BOOL busy = NO;
  BOOL read = srkc_transact_checked([shared stringByAppendingPathComponent:@SRKC_FILE], NO, &busy, ^BOOL(NSMutableArray<NSMutableDictionary *> *all) {
    items = makers ? [all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"creator IN %@", makers]] : all;
    return NO;
  });
  if (busy) {
    return @"The keychain is busy. Try again.";
  }
  NSData *d = read ? [NSPropertyListSerialization dataWithPropertyList:items format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] : nil;
  NSString *file = [part stringByAppendingPathComponent:@"Keychain.plist"];
  if (![d writeToFile:file atomically:NO] || chmod(file.fileSystemRepresentation, 0600)) {
    return @"Can't save the app's keychain items";
  }
  return nil;
}

// The same from a simulator, whose keychain can't be read.
static NSString *Import(NSString *ident, NSString *simulator, NSString *to) {
  NSDictionary<NSString *, NSString *> *groups = nil;
  NSError *e = nil;
  NSString *data = SRSimulatorContainer(simulator, ident, &groups, &e), *container = [to stringByAppendingPathComponent:@"Container"];
  if (!data) {
    return [NSString stringWithFormat:@"Can't find %@ in simulator %@: %@", ident, simulator, e.localizedDescription];
  }
  if (!Clone(data, container)) {
    return [NSString stringWithFormat:@"Can't clone the app's container: %s", strerror(errno)];
  }
  [NSFileManager.defaultManager removeItemAtPath:[container stringByAppendingPathComponent:SRContainerMetadata] error:nil];
  for (NSString *path in groups.allValues) {
    NSString *copy = [[[to stringByAppendingPathComponent:SRStatePart] stringByAppendingPathComponent:@"Groups"] stringByAppendingPathComponent:path.lastPathComponent];
    NSString *file = [copy stringByAppendingPathComponent:SRContainerMetadata];
    if (!Clone(path, copy)) {
      return [NSString stringWithFormat:@"Can't clone an app group's container: %s", strerror(errno)];
    }
    NSMutableDictionary *metadata = [NSMutableDictionary dictionaryWithContentsOfFile:file];
    metadata[@"MCMMetadataCreator"] = ident;   // there it is installd
    [metadata writeToFile:file atomically:NO];
  }
  return nil;
}

static NSString *PutKeychainItems(NSString *shared, NSArray *items, NSArray *lost) {
  BOOL written = srkc_transact([shared stringByAppendingPathComponent:@SRKC_FILE], YES, ^BOOL(NSMutableArray<NSMutableDictionary *> *all) {
    [all removeObjectsInArray:lost];
    [all addObjectsFromArray:items];
    return lost.count || items.count;
  });
  return written ? nil : @"Can't write the keychain";
}

static NSString *RestoreIn(NSString *work, NSString *ident, NSString *profile, NSString *from) {
  SRDataLoss *loss = [[SRDataLoss alloc] initWithIdentifier:ident profile:profile from:from];
  if (loss.problem) {
    return loss.problem;
  }
  NSString *container = [SREnvironment containerPathForIdentifier:ident profile:profile], *newContainer = [work stringByAppendingPathComponent:@"Container"];
  if (from ? !Clone([from stringByAppendingPathComponent:@"Container"], newContainer) : mkdir(newContainer.fileSystemRepresentation, 0755)) {
    return [NSString stringWithFormat:@"Can't %@: %s", from ? @"clone the saved container" : @"make an empty container", strerror(errno)];
  }
  NSMutableDictionary<NSString *, NSString *> *replacements = [@{ container: newContainer } mutableCopy];
  if ([ident hasPrefix:SR_MAC_IDENTIFIER]) {
    return SRReplace(replacements, nil);
  }
  NSString *part = [from stringByAppendingPathComponent:SRStatePart], *savedGroups = [part stringByAppendingPathComponent:@"Groups"];
  NSString *shared = [SREnvironment sharedDirectoryForIdentifier:ident profile:profile];
  NSString *newShared = profile ? [newContainer stringByAppendingString:[shared substringFromIndex:container.length]] : [work stringByAppendingPathComponent:SRStatePart];
  NSDictionary *lost = profile ? @{} : loss.groups, *saved = SRAppGroupsIn(savedGroups, nil);
  for (NSString *group in [[NSSet setWithArray:lost.allKeys] setByAddingObjectsFromArray:saved.allKeys]) {
    // in a named profile it is called like the group; containermanagerd knows a group by its directory's name, so one
    // that is there keeps it
    NSString *name = [SRAppGroupsFolder stringByAppendingPathComponent:profile ? group : lost[group] ?: NSUUID.UUID.UUIDString];
    NSString *old = [shared stringByAppendingPathComponent:name], *new = [newShared stringByAppendingPathComponent:name];
    BOOL cloned = saved[group] ? Clone([savedGroups stringByAppendingPathComponent:saved[group]], new)
                               : Clone([old stringByAppendingPathComponent:SRContainerMetadata], [new stringByAppendingPathComponent:SRContainerMetadata]);
    if (!cloned) {
      return [NSString stringWithFormat:@"Can't clone app group %@: %s", group, strerror(errno)];
    }
    if (!profile) {
      replacements[old] = new;
    }
  }
  NSString *keychain = [part stringByAppendingPathComponent:@"Keychain.plist"];
  NSArray *items = [NSArray arrayWithContentsOfFile:keychain];
  if (!items && [NSFileManager.defaultManager fileExistsAtPath:keychain ?: @""]) {
    return @"The saved keychain items can't be read";
  }
  NSString *problem = profile ? PutKeychainItems(newShared, items ?: @[], @[]) : nil;
  if (problem) {
    return problem;
  }
  return SRReplace(replacements, ^NSString *{
    return profile ? nil : PutKeychainItems(shared, items ?: @[], loss.keychainItems ?: @[]);
  });
}
static NSString *Restore(NSString *ident, NSString *profile, NSString *from) {
  if (from && access(from.fileSystemRepresentation, F_OK)) {
    return @"The saved state is gone";
  }
  NSString *work = NewState(), *problem = RestoreIn(work, ident, profile, from);
  SRDiscard(work);
  if (!problem) {   // cfprefsd takes a domain a container lacks from here
    [NSFileManager.defaultManager removeItemAtPath:[[SREnvironment dataDirectory] stringByAppendingFormat:@"/Library/Preferences/%@.plist", ident] error:nil];
  }
  return problem;
}

@implementation SRServer (State)

// The apps that ran here (app/system/installed.m) and are called `name`.
static NSArray<NSString *> *Called(NSString *name) {
  NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
  NSString *apps = [[SREnvironment dataDirectory] stringByAppendingPathComponent:@"Library/SkyRoom/Apps"];
  for (NSString *ident in [NSFileManager.defaultManager contentsOfDirectoryAtPath:apps error:nil]) {
    NSString *path = SRPathOfApp(ident);
    NSDictionary *info = SRProblemWithPaths(@[ path ?: @"" ]) ? nil : [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
    NSArray *names = @[ ident, info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"", info[@"CFBundleExecutable"] ?: @"",
                        path.lastPathComponent.stringByDeletingPathExtension ?: @"" ];
    if ([names indexOfObjectPassingTest:^BOOL(NSString *n, NSUInteger i, BOOL *stop) {
      return [n caseInsensitiveCompare:name] == NSOrderedSame;
    }] != NSNotFound) {
      [found addObject:ident];
    }
  }
  return [found.array sortedArrayUsingSelector:@selector(compare:)];
}

// The app that is at a path, that a running one or one that ran is called, or that has data under this bundle ID.
- (NSString *)identifierOf:(NSString *)app error:(NSDictionary **)err {
  if (!app) {   // it would be the one app here whose .app is gone
    *err = SRError(@"usage", @"which app?");
    return nil;
  }
  NSString *closed = SRProblemWithPaths(@[ app ]);
  if (closed) {
    *err = SRError(@"failed", @"%@", closed);
    return nil;
  }
  if (app.absolutePath && [NSFileManager.defaultManager fileExistsAtPath:app]) {
    BOOL bundle = [app.pathExtension isEqual:@"app"];
    return [SREnvironment containerIdentifierForExecutable:bundle ? [SRAppInfo infoWithPath:app].executablePath : app];
  }
  NSMutableOrderedSet<NSString *> *ran = [NSMutableOrderedSet orderedSet];
  for (SRRequest *r in [self runsNamed:app]) {
    [ran addObject:r.identifier];
  }
  BOOL (^known)(NSString *) = ^(NSString *ident) {
    return (BOOL)([SREnvironment.containerIdentifiers containsObject:ident] || SRSavedStates(ident).count);
  };
  NSString *mac = [SR_MAC_IDENTIFIER stringByAppendingString:app];
  if (!ran.count && known(app) != known(mac)) {
    return known(app) ? app : mac;
  }
  NSMutableOrderedSet<NSString *> *called = [ran mutableCopy];
  [called addObjectsFromArray:Called(app)];
  [called addObjectsFromArray:ran.count ? @[] : @[ app, mac ]];
  [called filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *ident, id bindings) {
    return known(ident);
  }]];
  called = called.count ? called : ran;
  if (called.count == 1) {
    return called[0];
  }
  *err = called.count ? SRError(@"ambiguous_app", @"\"%@\" is several apps: %@. Give its .app, or another of these", app, [called.array componentsJoinedByString:@", "])
                      : SRError(@"no_such_app", @"No app \"%@\" has any data here: give its bundle ID (skyroom profiles lists them), its .app or its name", app);
  return nil;
}

// The app a request names, and the profile it means: that of the one instance there is, unless the request says.
- (NSString *)identifierFor:(NSDictionary *)d profile:(NSString **)profile error:(NSDictionary **)err {
  NSString *app = SRString(d, @"app") ?: SRString(d, @"instance"), *given = SRString(d, @"profile");
  if (!app && d[@"app"]) {   // an empty name isn't the app that runs
    return [self identifierOf:nil error:err];
  }
  BOOL ofAll = [@[ @"list", @"delete" ] containsObject:SRString(d, @"do") ?: @""];   // the states of all its profiles
  NSSet<NSString *> *running = given || ofAll ? [self identifiersRunningAs:app profile:given] : nil;
  if (!given && !ofAll && (!app.absolutePath || [d[@"do"] isEqual:@"save"] || [d[@"do"] isEqual:@"restore"])) {
    NSDictionary *none = nil;
    SRRequest *ended = nil, *r = [self instanceToLookAt:app profile:nil ended:&ended error:&none];
    if ([none[@"code"] isEqual:@"ambiguous_app"]) {
      *err = none;
      return nil;
    }
    *profile = r ? r.profile : app.absolutePath ? nil : ended.profile;
    if (r) {
      return r.identifier;
    }
  }
  NSString *ident = running.count == 1 ? running.anyObject : [self identifierOf:app error:err];
  *profile = given && ident ? [SREnvironment profile:given of:ident] : *profile;
  return ident;
}

- (NSDictionary *)listStatesOf:(NSString *)only profile:(NSString *)profile {
  NSMutableArray *states = [NSMutableArray array];
  for (NSString *ident in only ? @[ only ] : [[NSFileManager.defaultManager contentsOfDirectoryAtPath:SRStatesOf(@"") error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
    if ([ident hasPrefix:@"."]) {   // .new, .trash
      continue;
    }
    for (NSDictionary *state in SRSavedStates(ident)) {
      if (!profile || [SREnvironment profile:state[@"profile"] isProfile:profile]) {
        [states addObject:state];
      }
    }
  }
  return @{ @"states": states };
}

// Those of an iOS app are with cfprefsd, which writes them when it ends; simns starts it again when it is needed (docs/simns.md).
- (void)letGoOfPreferencesOf:(NSString *)ident {
  if (![ident hasPrefix:SR_MAC_IDENTIFIER]) {
    [self stopSimDaemonsNamed:@"cfprefsd"];
  }
}

- (NSDictionary *)saveState:(NSString *)name of:(NSString *)ident profile:(NSString *)profile {
  if (![NSFileManager.defaultManager fileExistsAtPath:[SREnvironment containerPathForIdentifier:ident profile:profile]]) {
    return SRError(@"failed", @"%@ has no data in profile %@", ident, profile ?: @"default");
  }
  // An app that runs stands still meanwhile, so its files fit together as they would after a crash.
  NSArray<SRRequest *> *running = [_runs.running filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRequest *r, id bindings) {
    return [r isIn:profile of:ident] && !r.session.suspended;
  }]];
  for (SRRequest *r in running) {
    SignalApp(r.session, SIGSTOP);
  }
  [self letGoOfPreferencesOf:ident];
  NSString *new = NewState(), *problem = Save(ident, profile, new);
  for (SRRequest *r in running) {
    SignalApp(r.session, SIGCONT);
  }
  return [self keep:new problem:problem as:name of:ident profile:profile];
}

- (NSString *)deleteState:(NSString *)name of:(NSString *)ident {
  return SRDiscard([SRStatesOf(ident) stringByAppendingPathComponent:name]) ? nil : [NSString stringWithFormat:@"Can't delete the state %@: %s", name, strerror(errno)];
}

- (NSDictionary *)keep:(NSString *)new problem:(NSString *)problem as:(NSString *)name of:(NSString *)ident profile:(NSString *)profile {
  if (!problem && ![@{ @"savedAt": NSDate.date, @"profile": profile ?: @"default" } writeToFile:[new stringByAppendingPathComponent:@"Info.plist"] atomically:NO]) {
    problem = @"Can't write the state's Info.plist";
  }
  problem = problem ?: SRReplace(@{ [SRStatesOf(ident) stringByAppendingPathComponent:name]: new }, nil);
  SRDiscard(new);
  return problem ? SRError(@"failed", @"%@", problem) : SRStateNamed(name, ident);
}

// New profiles with the data of another, for `skyroom capture -p`.
- (NSDictionary *)copyProfile:(NSString *)profile of:(NSString *)ident to:(NSArray<NSString *> *)names {
  if (access([SREnvironment containerPathForIdentifier:ident profile:profile].fileSystemRepresentation, F_OK)) {
    NSMutableDictionary *none = [[self noProfile:profile of:ident] mutableCopy];
    none[@"error"] = [none[@"error"] stringByAppendingString:@". Without -p each run starts with no data, in a profile of its own"];
    return none;
  }
  [self letGoOfPreferencesOf:ident];
  NSString *state = NewState(), *problem = Save(ident, profile, state);
  for (NSString *name in names) {
    NSString *to = [SREnvironment containerPathForIdentifier:ident profile:name];
    problem = problem ?: access(to.fileSystemRepresentation, F_OK) ? Restore(ident, name, state) : [name stringByAppendingString:@" exists"];
    if (problem) {
      break;
    }
    SRSetDisposable(to, YES);
  }
  SRDiscard(state);
  return problem ? SRError(@"failed", @"Can't copy profile %@: %@", profile, problem) : @{ @"id": ident };
}

- (void)stateRequest:(NSDictionary *)d client:(SRClient *)client {
  NSString *what = SRString(d, @"do"), *name = SRString(d, @"name"), *profile = nil;
  NSDictionary *err = nil;
  NSString *problem = [SREnvironment problemWithProfileName:SRString(d, @"profile")];
  if (problem) {
    [client finish:SRError(@"usage", @"%@", problem)];
    return;
  }
  if ([what isEqual:@"list"] && !d[@"app"]) {
    [client finish:[self listStatesOf:nil profile:SRString(d, @"profile")]];
    return;
  }
  NSString *simulator = [what isEqual:@"import"] ? SRString(d, @"simulator") : nil;
  NSString *ident = [self identifierFor:d profile:&profile error:&err];
  if (!ident && simulator && ![SRString(d, @"app") containsString:@"/"] && ![SRString(d, @"app") hasPrefix:@"."]) {
    ident = SRString(d, @"app");   // a bundle ID the simulator knows
  }
  if (!ident) {
    [client finish:err];
    return;
  }
  if ([what isEqual:@"list"]) {
    [client finish:[self listStatesOf:ident profile:SRString(d, @"profile")]];
    return;
  }
  if (simulator && [ident hasPrefix:SR_MAC_IDENTIFIER]) {
    [client finish:SRError(@"ios_only", @"%@ is a macOS app: what it has on this Mac can't be taken over. Run it, bring it where it should begin, and skyroom state save keeps that", ident)];
    return;
  }
  if (!name || [SREnvironment problemWithProfileName:name]) {   // as with a profile, it names a directory
    [client finish:SRError(@"usage", @"Invalid name for a state: use up to 64 letters, digits, spaces, '.', '_' and '-', not starting with '.' or a space")];
    return;
  }
  if (simulator) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSString *new = NewState(), *problem = Import(ident, simulator, new);
      dispatch_async(dispatch_get_main_queue(), ^{
        [client finish:[self keep:new problem:problem as:name of:ident profile:nil]];
      });
    });
    return;
  }
  if ([what isEqual:@"save"]) {
    [client finish:[self saveState:name of:ident profile:profile]];
    return;
  }
  NSDictionary *state = SRStateNamed(name, ident);
  if (!state) {
    [client finish:SRError(@"no_such_state", @"%@ has no state \"%@\" (skyroom state list shows them)", ident, name)];
    return;
  }
  if ([what isEqual:@"delete"]) {
    if (d[@"profile"] && ![SREnvironment profile:state[@"profile"] isProfile:profile]) {
      [client finish:SRError(@"no_such_state", @"The state \"%@\" of %@ is from profile %@", name, ident, state[@"profile"])];
      return;
    }
    NSString *why = [self deleteState:name of:ident];
    [client finish:why ? SRError(@"failed", @"%@", why) : state];
    return;
  }
  SRClaim *restore = [SRClaim new];
  restore.title = restore.identifier = ident;
  restore.profile = profile;
  restore.data = state;
  SRClaim *other = [_runs hold:restore];
  if (other) {
    [client finish:SRError(@"failed", @"%@", [self whyNot:restore besides:other])];
    return;
  }
  [self makeWayFor:restore then:^{
    NSString *why = [self giveDataTo:restore];
    [self->_runs letGo:restore];
    [self scheduleIdleCheck];
    NSMutableDictionary *reply = [state mutableCopy];
    reply[@"profile"] = profile ?: @"default";
    reply[@"launchID"] = [self->_runs.ended filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRequest *r, id bindings) {
      return [r isIn:profile of:ident];
    }]].lastObject.launchID;
    [client finish:why ? SRError(@"failed", @"%@", why) : reply];
  }];
}

- (NSString *)giveDataTo:(SRClaim *)c {
  if (!c.data) {
    return nil;
  }
  NSString *name = c.data[@"name"], *container = SRContainerOf(c);
  [self letGoOfPreferencesOf:c.identifier];
  BOOL disposable = access(container.fileSystemRepresentation, F_OK) || SRIsDisposable(container);
  NSString *why = Restore(c.identifier, c.profile, name ? [SRStatesOf(c.identifier) stringByAppendingPathComponent:name] : nil);
  SRSetDisposable(container, disposable);
  LOG(@"restored state %@ of %@ in profile %@%@", name ?: @"(empty)", c.identifier, c.profile ?: @"default", why ? [@": " stringByAppendingString:why] : @"");
  c.data = nil;
  return why;
}
@end
