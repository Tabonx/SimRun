// state.m — `simrun state`: an app's data as it is now under a name, and back (server.h, docs/determinism.md). A state is
// a directory, <data>/States/<bundle ID>/<name>, of APFS clones, which take no time and no space until something changes:
//
//   Info.plist                     savedAt, profile
//   Container/                     the app's data container: files, preferences, cookies, web data
//   <platform>/Groups/<UUID>/      the app group containers it made
//   <platform>/Keychain.plist      the keychain items it added
// The last two are apart from the container for every profile, so that a state fits all of them.
#import "server.h"
#include <sys/clonefile.h>
#include "keychain.h"
#import "running/running.h"

static BOOL Clone(NSString *from, NSString *to) {
  [NSFileManager.defaultManager createDirectoryAtPath:to.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  return clonefile(from.fileSystemRepresentation, to.fileSystemRepresentation, CLONE_NOFOLLOW) == 0;
}

// An empty directory for a state to be put together in.
static NSString *NewState(void) {
  NSString *new = [SRStatesOf(@".new") stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
  [NSFileManager.defaultManager createDirectoryAtPath:new withIntermediateDirectories:YES attributes:nil error:nil];
  return new;
}

static NSString *Save(NSString *ident, NSString *profile, NSString *to) {
  if (!Clone([SREnvironment containerPathForIdentifier:ident profile:profile], [to stringByAppendingPathComponent:@"Container"])) {
    return [NSString stringWithFormat:@"Can't clone the app's container: %s", strerror(errno)];
  }
  if (!SRDiscard([to stringByAppendingPathComponent:@"Container/Library/SimRun/Shared"])) {
    return [NSString stringWithFormat:@"Can't leave the app groups out of its container: %s", strerror(errno)];
  }
  NSSet *makers = SRMakersFor(ident, profile);
  for (SRPlatform platform in SRPlatforms()) {
    NSString *shared = [SREnvironment sharedDirectoryForIdentifier:ident profile:profile platform:platform];
    NSString *part = [to stringByAppendingPathComponent:platform];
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
    NSString *copy = [[[to stringByAppendingPathComponent:SRPlatformIOS] stringByAppendingPathComponent:@"Groups"] stringByAppendingPathComponent:path.lastPathComponent];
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
  NSMutableDictionary<SRPlatform, NSArray *> *items = [NSMutableDictionary dictionary];
  for (SRPlatform platform in SRPlatforms()) {
    NSString *part = [from stringByAppendingPathComponent:platform], *savedGroups = [part stringByAppendingPathComponent:@"Groups"];
    NSString *shared = [SREnvironment sharedDirectoryForIdentifier:ident profile:profile platform:platform];
    NSString *newShared = profile ? [newContainer stringByAppendingString:[shared substringFromIndex:container.length]] : [work stringByAppendingPathComponent:platform];
    NSDictionary *lost = profile ? @{} : loss.groups[platform], *saved = SRAppGroupsIn(savedGroups, nil);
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
    items[platform] = [NSArray arrayWithContentsOfFile:keychain];
    if (!items[platform] && [NSFileManager.defaultManager fileExistsAtPath:keychain ?: @""]) {
      return @"The saved keychain items can't be read";
    }
    NSString *problem = profile ? PutKeychainItems(newShared, items[platform] ?: @[], @[]) : nil;
    if (problem) {
      return problem;
    }
  }
  return SRReplace(replacements, ^NSString *{
    NSString *problem = nil;
    for (SRPlatform platform in profile ? @[] : SRPlatforms()) {
      problem = problem ?: PutKeychainItems([SREnvironment sharedDirectoryForIdentifier:ident profile:nil platform:platform], items[platform] ?: @[], loss.keychainItems[platform] ?: @[]);
    }
    return problem;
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

- (NSArray<SRRequest *> *)launchesOf:(NSString *)ident profile:(NSString *)profile {
  NSMutableArray *found = [NSMutableArray array];
  for (SRRequest *r in self.launches) {
    if ([SREnvironment profile:r.profile isProfile:profile] && [r.identifier isEqualToString:ident]) {
      [found addObject:r];
    }
  }
  return found;
}

// The apps that ran here (app/system/installed.m) and are called `name`.
static NSArray<NSString *> *Called(NSString *name) {
  NSMutableOrderedSet<NSString *> *found = [NSMutableOrderedSet orderedSet];
  for (SRPlatform platform in SRPlatforms()) {
    NSString *apps = [[SREnvironment deviceDataDirectoryForPlatform:platform] stringByAppendingPathComponent:@"Library/SimRun/Apps"];
    for (NSString *ident in [NSFileManager.defaultManager contentsOfDirectoryAtPath:apps error:nil]) {
      NSString *path = [NSDictionary dictionaryWithContentsOfFile:[apps stringByAppendingPathComponent:ident]][@"path"];
      NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"Info.plist"]];
      NSArray *names = @[ ident, info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: @"", info[@"CFBundleExecutable"] ?: @"",
                          path.lastPathComponent.stringByDeletingPathExtension ?: @"" ];
      if ([names indexOfObjectPassingTest:^BOOL(NSString *n, NSUInteger i, BOOL *stop) {
        return [n caseInsensitiveCompare:name] == NSOrderedSame;
      }] != NSNotFound) {
        [found addObject:ident];
      }
    }
  }
  return [found.array sortedArrayUsingSelector:@selector(compare:)];
}

// The app that is at a path, that a running one or one that ran is called, or that has data under this bundle ID.
- (NSString *)identifierOf:(NSString *)app error:(NSDictionary **)err {
  if (app.absolutePath && [NSFileManager.defaultManager fileExistsAtPath:app]) {
    BOOL bundle = [app.pathExtension isEqual:@"app"];
    return [SREnvironment containerIdentifierForExecutable:bundle ? [SRAppInfo infoWithPath:app].executablePath : app];
  }
  NSMutableOrderedSet<NSString *> *ran = [NSMutableOrderedSet orderedSet];
  for (SRRequest *r in [[self runningInstances] arrayByAddingObjectsFromArray:_ended]) {
    if ([self instanceMatching:app profile:nil among:@[ r ] error:nil]) {
      [ran addObject:r.identifier];
    }
  }
  BOOL (^known)(NSString *) = ^(NSString *ident) {
    return (BOOL)([SREnvironment.containerIdentifiers containsObject:ident] || SRSavedStates(ident).count);
  };
  if (!ran.count && app && known(app)) {
    return app;
  }
  NSMutableOrderedSet<NSString *> *called = [ran mutableCopy];
  [called addObjectsFromArray:Called(app ?: @"")];
  [called filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *ident, id bindings) {
    return known(ident);
  }]];
  called = called.count ? called : ran;
  if (called.count == 1) {
    return called[0];
  }
  *err = called.count ? SRError(@"ambiguous_app", @"\"%@\" is several apps: %@. Give a bundle ID", app, [called.array componentsJoinedByString:@", "])
                      : SRError(@"no_such_app", @"No app \"%@\" has any data here: give its bundle ID (simrun profiles lists them), its .app or its name", app);
  return nil;
}

// The app a request names, and the profile it means: that of the one instance there is, unless the request says.
- (NSString *)identifierFor:(NSDictionary *)d profile:(NSString **)profile error:(NSDictionary **)err {
  NSString *app = SRString(d, @"app") ?: SRString(d, @"instance"), *given = SRString(d, @"profile");
  if (!given && (!app.absolutePath || [d[@"do"] isEqual:@"save"] || [d[@"do"] isEqual:@"restore"])) {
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
  NSString *ident = [self identifierOf:app error:err];
  *profile = given && ident ? [SREnvironment profile:given of:ident] : *profile;
  return ident;
}

- (NSDictionary *)listStatesOf:(NSString *)only {
  NSMutableArray *states = [NSMutableArray array];
  for (NSString *ident in only ? @[ only ] : [[NSFileManager.defaultManager contentsOfDirectoryAtPath:SRStatesOf(@"") error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
    if ([ident hasPrefix:@"."]) {   // .new, .trash
      continue;
    }
    [states addObjectsFromArray:SRSavedStates(ident)];
  }
  return @{ @"states": states };
}

- (NSDictionary *)saveState:(NSString *)name of:(NSString *)ident profile:(NSString *)profile {
  if (![NSFileManager.defaultManager fileExistsAtPath:[SREnvironment containerPathForIdentifier:ident profile:profile]]) {
    return SRError(@"failed", @"%@ has no data in profile %@", ident, profile ?: @"default");
  }
  // An app that runs stands still meanwhile, so its files fit together as they would after a crash. Its preferences are
  // with cfprefsd, which writes them when it ends; simns starts it again when it is needed (docs/simns.md).
  NSArray<SRRequest *> *running = [self launchesOf:ident profile:profile];
  for (SRRequest *r in running) {
    if (r.session.pid > 0 && !r.session.suspended) {
      kill(r.session.pid, SIGSTOP);
    }
  }
  [self stopSimDaemonsNamed:@"cfprefsd"];
  NSString *new = NewState(), *problem = Save(ident, profile, new);
  for (SRRequest *r in running) {
    if (r.session.pid > 0 && !r.session.suspended) {
      kill(r.session.pid, SIGCONT);
    }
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

// New profiles with the data of another, for `simrun capture -p`.
- (NSDictionary *)copyProfile:(NSString *)profile of:(NSString *)ident to:(NSArray<NSString *> *)names {
  if (access([SREnvironment containerPathForIdentifier:ident profile:profile].fileSystemRepresentation, F_OK)) {
    return SRError(@"failed", @"%@ has no profile \"%@\"", ident, profile);
  }
  [self stopSimDaemonsNamed:@"cfprefsd"];   // it writes what it holds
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
  if ([what isEqual:@"list"] && !d[@"app"]) {
    [client finish:[self listStatesOf:nil]];
    return;
  }
  NSString *problem = [SREnvironment problemWithProfileName:SRString(d, @"profile")];
  if (problem) {
    [client finish:SRError(@"usage", @"%@", problem)];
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
    [client finish:[self listStatesOf:ident]];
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
    [client finish:SRError(@"no_such_state", @"%@ has no state \"%@\" (simrun state list shows them)", ident, name)];
    return;
  }
  if ([what isEqual:@"delete"]) {
    NSString *why = [self deleteState:name of:ident];
    [client finish:why ? SRError(@"failed", @"%@", why) : state];
    return;
  }
  SRRequest *r = [SRRequest new];
  r.title = r.identifier = ident;
  r.profile = profile;
  r.data = state;
  SRRequest *other = [self hold:r];
  if (other) {
    [client finish:SRError(@"failed", @"%@", [self whyNot:r besides:other])];
    return;
  }
  [self makeWayFor:r then:^{
    NSString *why = [self giveDataTo:r];
    [self->_preparing removeObject:r];
    [self scheduleIdleCheck];
    NSMutableDictionary *reply = [state mutableCopy];
    reply[@"profile"] = profile ?: @"default";
    [client finish:why ? SRError(@"failed", @"%@", why) : reply];
  }];
}

- (NSString *)giveDataTo:(SRRequest *)r {
  if (!r.data) {
    return nil;
  }
  NSString *name = r.data[@"name"], *container = SRContainerOf(r);
  [self stopSimDaemonsNamed:@"cfprefsd"];   // it has the app's preferences in memory
  BOOL disposable = access(container.fileSystemRepresentation, F_OK) || SRIsDisposable(container);
  NSString *why = Restore(r.identifier, r.profile, name ? [SRStatesOf(r.identifier) stringByAppendingPathComponent:name] : nil);
  SRSetDisposable(container, disposable);
  LOG(@"restored state %@ of %@ in profile %@%@", name ?: @"(empty)", r.identifier, r.profile ?: @"default", why ? [@": " stringByAppendingString:why] : @"");
  r.data = nil;
  return why;
}
@end
