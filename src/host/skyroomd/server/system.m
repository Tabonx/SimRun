// system.m — `skyroom openurl`, `background`, `push`…: what iOS does to an app (docs/system.md). The app's system module
// does it, asked by a script; what is here is what the app can't do itself: being launched for it.
#import "server.h"
#import "closed/closed.h"
#import "device/tool.h"
#import "isolation/isolation.h"
#include <sys/stat.h>

static NSString *JSON(id object) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingFragmentsAllowed error:nil];
  return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

NSDictionary<NSString *, NSString *> *SRLaunchVariables(NSDictionary *run) {
  NSDictionary *launch = run[@"launch"];
  return launch ? @{ @"SYSTEM_LAUNCH": JSON(launch) } : nil;
}

// A copy of simstore in a bundle that says it is the app: storekitd knows its clients by theirs. nil if the app is gone.
static NSString *StoreProgram(NSString *ident) {
  NSString *shared = [SREnvironment.dataDirectory stringByAppendingPathComponent:@"Library/SkyRoom"];
  NSString *info = [SRPathOfApp(ident) stringByAppendingPathComponent:@"Info.plist"], *name = [NSDictionary dictionaryWithContentsOfFile:info][@"CFBundleExecutable"];
  if (!name) {
    return nil;
  }
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *bundle = [[shared stringByAppendingPathComponent:@"Stores"] stringByAppendingPathComponent:[ident stringByAppendingPathExtension:@"app"]];
  NSString *program = [bundle stringByAppendingPathComponent:name], *tool = [SREnvironment.libraryDirectory stringByAppendingPathComponent:@"simstore"];
  NSString *copy = [bundle stringByAppendingPathComponent:@"Info.plist"];
  if ([fm contentsEqualAtPath:info andPath:copy] && [fm contentsEqualAtPath:tool andPath:program]) {   // another profile's may run
    return program;
  }
  [fm removeItemAtPath:bundle error:nil];
  [fm createDirectoryAtPath:bundle withIntermediateDirectories:YES attributes:nil error:nil];
  [fm copyItemAtPath:info toPath:copy error:nil];
  return [fm copyItemAtPath:tool toPath:program error:nil] ? program : nil;
}

// The StoreKit file of a scheme that runs `app`, if Xcode built it into DerivedData, or nil. Nothing says which scheme built it:
// the one named like the app goes first, then the others by name.
static NSString *SchemeStore(NSString *app) {
  NSString *project = nil;
  for (NSString *path = app; !project && path.length > 1; path = path.stringByDeletingLastPathComponent) {
    project = [NSDictionary dictionaryWithContentsOfFile:[path stringByAppendingPathComponent:@"info.plist"]][@"WorkspacePath"];
  }
  if (![project isKindOfClass:NSString.class] || ![project.pathExtension isEqual:@"xcodeproj"] || SRNeedsConsent(project)) {
    return nil;
  }
  NSString *query = [NSString stringWithFormat:@"//LaunchAction[.//BuildableReference/@BuildableName=\"%@\"]/StoreKitConfigurationFileReference/@identifier", app.lastPathComponent];
  NSArray *files = [[NSFileManager.defaultManager enumeratorAtPath:project].allObjects pathsMatchingExtensions:@[ @"xcscheme" ]];
  NSString *own = app.lastPathComponent.stringByDeletingPathExtension;
  files = [files sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
    a = a.lastPathComponent.stringByDeletingPathExtension;
    b = b.lastPathComponent.stringByDeletingPathExtension;
    BOOL first = ![a caseInsensitiveCompare:own], second = ![b caseInsensitiveCompare:own];
    return first != second ? (first ? NSOrderedAscending : NSOrderedDescending) : [a compare:b];
  }];
  for (NSString *name in files) {
    NSURL *scheme = [NSURL fileURLWithPath:[project stringByAppendingPathComponent:name]];
    NSXMLDocument *document = [[NSXMLDocument alloc] initWithContentsOfURL:scheme options:0 error:nil];
    NSString *file = [document nodesForXPath:query error:nil].firstObject.stringValue;
    if (file) {   // relative to project.xcworkspace in the project
      return [project stringByAppendingPathComponent:[@"project.xcworkspace" stringByAppendingPathComponent:file]].stringByStandardizingPath;
    }
  }
  return nil;
}
void SRCopySchemeStore(NSString *app, NSString *container) {
  NSString *file = SchemeStore(app);
  NSData *store = file && !SRNeedsConsent(file) ? [NSData dataWithContentsOfFile:file] : nil;
  NSString *copy = [container stringByAppendingPathComponent:@SR_SCHEME_STORE];
  if (store) {
    [NSFileManager.defaultManager createDirectoryAtPath:copy.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [store writeToFile:copy atomically:YES];
  } else {
    unlink(copy.fileSystemRepresentation);
  }
}

// The runtime whose store the app used last in `container`, or nil.
static NSString *StoreRuntime(NSString *container) {
  NSString *stores = [container stringByAppendingPathComponent:@"Library/SkyRoom/StoreKit"], *root = nil;
  struct stat st, last = {0};
  for (SRRuntime *rt in SREnvironment.installedRuntimes) {
    if (!stat([[stores stringByAppendingPathComponent:rt.build] stringByAppendingPathComponent:@"on"].fileSystemRepresentation, &st) &&
        st.st_mtime > last.st_mtime) {
      last = st;
      root = rt.root;
    }
  }
  return root;
}

@implementation SRServer (System)
- (void)systemRequest:(NSDictionary *)d client:(SRClient *)client {
  NSString *name = d[@"name"];
  NSDictionary *args = d[@"args"] ?: @{};
  // files that the app has to reach for it, also one run with --sandbox
  NSURL *url = [name isEqual:@"openurl"] ? [NSURL URLWithString:SRString(args, @"url") ?: @""] : nil;
  id paths = args[@"paths"] ?: args[@"directory"] ?: ([name isEqual:@"store"] ? args[@"value"] : url.fileURL ? url.path : nil);
  paths = [paths isKindOfClass:NSArray.class] ? paths : paths ? @[ paths ] : @[];
  paths = [paths filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id path, id b) {
    return [path isKindOfClass:NSString.class] && [path isAbsolutePath];
  }]];
  NSString *closed = SRProblemWithPaths(paths);
  if (closed) {
    [client finish:SRError(@"failed", @"%@", closed)];
    return;
  }
  NSDictionary *err = nil;
  SRRequest *r = [self instanceFor:d client:client error:&err];
  BOOL launches = [name isEqual:@"openurl"] || [name isEqual:@"notifications-tap"] || ([name isEqual:@"push"] && [args[@"tap"] isEqual:@YES]);
  if ([err[@"code"] isEqual:@"ambiguous_app"]) {
    [client finish:err];
    return;
  }
  if (launches && [err[@"code"] isEqual:@"app_exited"]) {
    NSMutableDictionary *again = [d mutableCopy];
    again[@"launch"] = @{ @"name": name, @"args": args };
    [self relaunchRequest:again client:client];
    return;
  }
  if (!r && [name isEqual:@"store"]) {
    [self storeRequest:d client:client];
    return;
  }
  if (!r && [name isEqual:@"icloud"]) {
    [self iCloudRequest:d client:client];
    return;
  }
  NSMutableArray *tokens = [NSMutableArray array];
  for (NSString *path in paths) {
    NSString *token = [SRIsolation tokenForPath:path];
    [tokens addObjectsFromArray:token ? @[ token ] : @[]];
  }
  if (tokens.count) {
    NSMutableDictionary *more = [args mutableCopy];
    more[@"tokens"] = tokens;
    args = more;
  }
  NSMutableDictionary *eval = [d mutableCopy];
  eval[@"source"] = [NSString stringWithFormat:@"system.perform(%@, %@)", JSON(name), JSON(args)];
  eval[@"json"] = @YES;
  [self evalRequest:eval client:client];
}

// The data container of an app that doesn't run, whose request this is.
- (NSString *)containerFor:(NSDictionary *)d identifier:(NSString **)ident profile:(NSString **)profile error:(NSDictionary **)err {
  *ident = [self identifierFor:d profile:profile error:err];
  if ([*ident hasPrefix:SR_MAC_IDENTIFIER]) {
    *err = [self onlyForIOS:[NSString stringWithFormat:@"skyroom %@", d[@"name"]] app:*ident];
    return nil;
  }
  NSString *container = *ident ? [SREnvironment containerPathForIdentifier:*ident profile:*profile] : nil;
  if (container && access(container.fileSystemRepresentation, F_OK)) {
    *err = SRError(@"failed", @"%@ has no data in profile %@: run it there first", *ident, *profile ?: @"default");
  }
  return container;
}

// `icloud` of an app that doesn't run: it finds the account when it starts (app/system/icloud.m).
- (void)iCloudRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil, *args = d[@"args"];
  NSString *profile = nil, *ident = nil, *container = [self containerFor:d identifier:&ident profile:&profile error:&err];
  if (err) {
    [client finish:err];
    return;
  }
  NSString *file = [container stringByAppendingPathComponent:@"Library/SkyRoom/iCloud/account"];
  BOOL done = YES;
  if ([args[@"action"] isEqual:@"sign-in"]) {
    [NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    done = [args[@"value"] writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
  } else if (args[@"action"]) {
    done = !unlink(file.fileSystemRepresentation) || errno == ENOENT;
  }
  if (!done) {
    [client finish:SRError(@"failed", @"Can't write the simulated iCloud's account of %@", ident)];
    return;
  }
  NSString *account = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
  [client finish:@{ @"result": JSON(account ? @{ @"account": account } : @{}) }];
}

// `store` of an app that doesn't run: simstore does it, on the runtime the app used last.
- (void)storeRequest:(NSDictionary *)d client:(SRClient *)client {
  NSDictionary *err = nil;
  NSString *profile = nil, *ident = nil, *container = [self containerFor:d identifier:&ident profile:&profile error:&err];
  SRRequest *ended = nil;
  [self instanceToLookAt:ident profile:profile ?: @"default" ended:&ended error:nil];
  NSString *root = ended.runtimeRoot ?: StoreRuntime(container) ?: SREnvironment.runtimeRoot;
  NSString *closed = err ? nil : SRProblemWithPaths(@[ SRPathOfApp(ident) ?: @"" ]);
  err = closed ? SRError(@"failed", @"%@", closed) : err;
  NSString *program = err ? nil : StoreProgram(ident);
  if (!program) {
    [client finish:err ?: SRError(@"failed", @"The bundle of %@ is gone from where it ran: run it again first", ident)];
    return;
  }
  SRSimns *simns = [self simnsForRoot:root];
  [self when:simns up:^{
    mach_port_t port = simns ? [self newNamespaceIn:simns container:container] : MACH_PORT_NULL;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSData *said = nil;
      SRRunTool(program, @[ JSON(d[@"args"]) ], root, @{ @"HOME": container, @"CFFIXED_USER_HOME": container }, port, &said);
      NSDictionary *reply = said.length ? [NSJSONSerialization JSONObjectWithData:said options:0 error:nil] : nil;
      [client finish:reply ?: SRError(@"failed", @"Can't reach the App Store of %@ (simstore, see SkyRoom's log)", ident)];
    });
  }];
}
@end
