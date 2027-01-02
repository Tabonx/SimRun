// skyroom reload <app>: which files changed, compiling them, loading them and saying what came of it.
#import "reload.h"
#import "../build/build.h"
#include <CoreServices/CoreServices.h>

enum { EMPTY_DIAGNOSTICS = 268 };   // bytes

@interface SRReloader : NSObject {
@public
  NSString *_app, *_profile, *_command;
  NSArray<NSString *> *_files;
}
- (int)reload;
@end

@implementation SRReloader {
  NSMutableDictionary<NSString *, SRModule *> *_modules;   // by the directory of its object files
  NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *_final;
  NSMutableArray<NSDictionary *> *_built;   // files of the app: source, object, loaded
  NSString *_directory;                     // what this process of the app has loaded
  NSUInteger _count;
  pid_t _pid;
  BOOL _erasing;                            // the app was started with --reload
  dispatch_queue_t _queue;                  // --watch
  NSArray<SRRecording *> *_builds;          // those of `skyroom build` in its build folder, the last one first
  SRRecording *_recording;                  // the last of them that can be repeated
  BOOL _failed;                             // the last build that it started, or to run the app again
  BOOL _edited;                             // what is compiled, for certain: else a build may have read it before the edit
}

- (NSDictionary *)call:(NSString *)method with:(NSDictionary *)argument error:(NSDictionary **)error {
  NSString * (^quoted)(id) = ^(id value) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:nil] encoding:NSUTF8StringEncoding];
  };
  NSString *source = [NSString stringWithFormat:@"objc.send('SRReload', '%@'%@)", method, argument ? [@", " stringByAppendingString:quoted(quoted(argument))] : @""];
  NSMutableDictionary *request = [@{ @"action" : @"eval", @"instance" : _app, @"source" : source, @"timeout" : @60 } mutableCopy];
  request[@"profile"] = _profile;
  NSDictionary *answer = Request(request, NO);
  NSDictionary *result = nil;
  if ([answer[@"result"] isKindOfClass:NSString.class]) {
    result = [NSJSONSerialization JSONObjectWithData:[answer[@"result"] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    answer = result ? result : Error(@"failed", @"unexpected answer from the app");
  }
  if (answer[@"exception"]) {
    answer = Error(answer[@"code"] ?: @"failed", @"%@", answer[@"exception"]);
  }
  *error = answer[@"error"] ? answer : nil;
  return *error ? nil : result;
}

- (NSSet<NSString *> *)moduleNames {
  return [NSSet setWithArray:[_modules.allValues valueForKey:@"name"]];
}

- (SRModule *)moduleFor:(NSString *)object error:(NSString **)error {
  NSString *key = _command ?: object.stringByDeletingLastPathComponent ?: @"";
  _modules = _modules ?: [NSMutableDictionary dictionary];
  if (!_modules[key]) {
    _modules[key] = _command ? [SRModule moduleWithCommand:_command error:error] : [SRModule moduleWithObjects:key error:error];
  }
  return _modules[key];
}

// A source the app wasn't built from belongs to the module whose files are nearest to it.
- (NSString *)objectNear:(NSString *)source {
  NSString *best = nil;
  NSUInteger longest = 0;
  for (NSDictionary *file in _built) {
    NSUInteger common = [[file[@"source"] stringByDeletingLastPathComponent] commonPrefixWithString:source options:NSLiteralSearch].length;
    if (common > longest && file[@"object"]) {
      longest = common;
      best = file[@"object"];
    }
  }
  return best;
}

- (NSString *)newObjectFor:(NSString *)source {
  return [_directory stringByAppendingFormat:@"/%lu-%@.o", (unsigned long)_count++, source.lastPathComponent.stringByDeletingPathExtension];
}

- (NSDictionary *)entryFor:(NSString *)source object:(NSString *)object started:(NSDate *)started {
  NSDictionary *known = nil;
  for (NSDictionary *file in _built) {
    known = [file[@"source"] isEqual:source] ? file : known;
  }
  NSMutableDictionary *entry = [@{ @"source" : source, @"object" : object } mutableCopy];
  NSDate *built = known[@"object"] ? SRModified(known[@"object"]) : nil;
  entry[@"baseline"] = known[@"loaded"] ?: (built && [built compare:started] != NSOrderedDescending ? known[@"object"] : nil);
  if (!known) {
    entry[@"new"] = @(_built.count > 0);
  }
  return entry;
}

// Compiles `sources`, by module; the modules that others of these import first, for what they changed in their interfaces.
- (NSArray<NSDictionary *> *)compile:(NSArray<NSString *> *)sources started:(NSDate *)started error:(NSString **)error {
  NSMutableArray<SRModule *> *order = [NSMutableArray array];
  NSMapTable<SRModule *, NSMutableDictionary *> *objects = [NSMapTable strongToStrongObjectsMapTable];
  NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
  NSDate *now = NSDate.date;
  for (NSDictionary *file in _command ? @[] : _built) {
    if (file[@"object"] && !file[@"loaded"]) {
      continue;
    }
    SRModule *module = [self moduleFor:file[@"object"] ?: [self objectNear:file[@"source"]] error:error];
    if (!module) {
      return nil;
    }
    [module addSource:file[@"source"]];
    if (![objects objectForKey:module]) {   // others are compiled against what is loaded of it
      [objects setObject:[NSMutableDictionary dictionary] forKey:module];
      [order addObject:module];
    }
  }
  for (NSString *source in sources) {
    NSString *object = nil;
    for (NSDictionary *file in _built) {
      object = [file[@"source"] isEqual:source] ? file[@"object"] : object;
    }
    object = object ?: [self objectNear:source];
    if (!object && !_command) {
      *error = @"the app has no list of the files it was built from: pass the command that compiles it with --command";
      return nil;
    }
    SRModule *module = [self moduleFor:object error:error];
    if (!module) {
      return nil;
    }
    [module addSource:source];
    if (![objects objectForKey:module]) {
      [objects setObject:[NSMutableDictionary dictionary] forKey:module];
      [order addObject:module];
    }
    NSString *output = [self newObjectFor:source];
    [objects objectForKey:module][source] = output;
    [entries addObject:[self entryFor:source object:output started:started]];
  }
  [order sortUsingComparator:^NSComparisonResult(SRModule *a, SRModule *b) {   // a module imports all that those it imports do
    return [@(a.imported.count) compare:@(b.imported.count)];
  }];
  NSString *copies = [_directory stringByAppendingPathComponent:@"final"], *interfaces = [_directory stringByAppendingPathComponent:@"interfaces"];
  for (NSString *directory in @[ copies, interfaces ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
  }
  for (SRModule *module in order) {
    NSDictionary<NSString *, NSString *> *mine = [objects objectForKey:module];
    NSMutableDictionary *inputs = [NSMutableDictionary dictionary];
    for (NSString *source in _final) {
      NSString *copy = [copies stringByAppendingPathComponent:source.lastPathComponent];
      if ([module.sources containsObject:source] && [SRMakeFinal(source, _final[source]) writeToFile:copy atomically:YES]) {
        inputs[source] = copy;
      }
    }
    module.inputs = inputs;
    NSString *said = nil;
    if (![module compile:mine errors:&said]) {
      *error = said;
      return nil;
    }
    NSString *interface = [interfaces stringByAppendingFormat:@"/%@.swiftmodule", module.name];
    BOOL current = !mine.count && [module isOlderThan:SRModified(interface)];
    for (SRModule *other in order) {
      if (![other.imported containsObject:module.name]) {
        continue;
      }
      if (!current) {
        if (![module emitInterfaceTo:interface errors:&said]) {
          *error = said;
          return nil;
        }
        [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate : now } ofItemAtPath:interface error:nil];
        current = YES;
      }
      [other useInterface:interface of:module.name];
    }
  }
  for (NSDictionary *entry in entries) {   // an edit made while it compiled is newer than what it compiled
    [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate : now } ofItemAtPath:entry[@"object"] error:nil];
  }
  return entries;
}

static NSString *Reason(NSDictionary *difference, BOOL erasing) {
  NSString *symbol = SRDemangle(difference[@"symbol"]);
  NSString *subject = SRTypeName(difference[@"symbol"]);
  NSString *kind = difference[@"kind"], *detail = difference[@"detail"] ?: @"";
  if ([kind isEqual:@"layout"]) {
    return [NSString stringWithFormat:@"the layout of %@ changed%@", subject, detail.length ? [@": " stringByAppendingString:detail] : @""];
  }
  if ([kind isEqual:@"methods"]) {
    return [NSString stringWithFormat:@"methods of class %@ that can be overridden were removed, added or moved", subject];
  }
  if ([kind isEqual:@"protocol"]) {
    return [NSString stringWithFormat:@"the requirements of protocol %@ changed", subject];
  }
  if ([kind isEqual:@"body"]) {
    NSString *type = [subject componentsSeparatedByString:@" : "].firstObject;
    return [subject containsString:@" : SwiftUI.View"] && !erasing
               ? [NSString stringWithFormat:@"the body of %@ is a view of another type, which takes an app started with `skyroom run --reload`", type]
               : [NSString stringWithFormat:@"what is in the body of %@ has another type", type];
  }
  if ([kind isEqual:@"renewal"]) {
    return [NSString stringWithFormat:@"%@ takes a view whose stored properties changed", symbol];
  }
  return [NSString stringWithFormat:@"%@: %@ %@", kind, subject, detail];
}

- (int)refuse:(NSArray<NSDictionary *> *)differences because:(NSString *)reason {
  NSMutableOrderedSet<NSString *> *reasons = [NSMutableOrderedSet orderedSet];
  for (NSDictionary *difference in differences) {
    [reasons addObject:Reason(difference, _erasing)];
  }
  if (reason.length) {
    [reasons addObject:reason];
  }
  if (_recording) {
    return [self rebuildBecause:reasons.array];
  }
  return FailWith(Error(@"needs_relaunch", @"this change needs a relaunch, the app goes on as it was:\n  %@\nBuild the app and run it again. After a build with "
                                           @"`skyroom build <xcodebuild's arguments>`, reload does that itself.",
                        [reasons.array componentsJoinedByString:@"\n  "]), nil);
}

- (int)rebuildBecause:(NSArray<NSString *> *)reasons {
  if (!gJSON) {
    Print([NSString stringWithFormat:@"Can't reload this, building and starting the app again:\n  %@", [reasons componentsJoinedByString:@"\n  "]]);
    fflush(stdout);
  }
  _failed = YES;
  NSDictionary *result = SRBuild(_recording);
  if ([result[@"status"] intValue]) {
    if (gJSON) {
      return FailWith(Error(@"failed", @"the build failed, the app goes on as it was"), @{ @"diagnostics" : result[@"diagnostics"], @"output" : result[@"failed"] });
    }
    SRPrintDiagnostics(result);
    return Fail(@"the build failed, the app goes on as it was");
  }
  NSMutableDictionary *request = [@{ @"action" : @"relaunch", @"instance" : _app } mutableCopy];
  request[@"profile"] = _profile;
  NSDictionary *app = Request(request, NO);
  if (app[@"error"]) {
    return FailWith(app, nil);
  }
  _failed = NO;
  _pid = [app[@"pid"] intValue];
  _app = @(_pid).stringValue;
  _final = nil;
  _modules = nil;
  if (gJSON) {
    PrintJSON(@{ @"relaunched" : AppJSON(app), @"because" : reasons, @"buildMs" : @(lround([result[@"seconds"] doubleValue] * 1000)), @"diagnostics" : result[@"diagnostics"] });
  } else {
    NSString *how = result[@"xcodebuild"] ? [NSString stringWithFormat:@" with xcodebuild, for %@", result[@"xcodebuild"]] : @"";
    Print([NSString stringWithFormat:@"Built in %.1f s%@. %@ runs again: pid %d, usable after %.1f s", [result[@"seconds"] doubleValue], how, app[@"title"], _pid,
                                     [app[@"seconds"] doubleValue]]);
  }
  return kOK;
}

// "Type.member" for a class's method descriptor, as in the source.
static NSString *Member(NSString *symbol, NSSet<NSString *> *modules) {
  NSString *name = SRDeclarations(@[ [symbol substringToIndex:symbol.length - 2] ], modules).firstObject;
  NSRange end = [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"(<"]];
  return end.location == NSNotFound ? name : [name substringToIndex:end.location];
}

// Whether what doesn't fit is only methods added to classes, which can be compiled as final.
- (BOOL)finalize:(NSArray<NSDictionary *> *)differences in:(NSArray<NSDictionary *> *)objects {
  if (!differences.count) {
    return NO;
  }
  NSMutableDictionary<NSString *, NSMutableSet *> *added = [NSMutableDictionary dictionary];
  for (NSDictionary *difference in differences) {
    NSUInteger i = [[objects valueForKey:@"object"] indexOfObject:difference[@"object"]];
    if (![difference[@"kind"] isEqual:@"methods"] || [difference[@"removed"] count] || i == NSNotFound) {
      return NO;
    }
    NSString *source = objects[i][@"source"];
    added[source] = added[source] ?: [NSMutableSet set];
    for (NSString *symbol in difference[@"added"]) {
      [added[source] addObject:Member(symbol, self.moduleNames) ?: @""];
    }
  }
  _final = _final ?: [NSMutableDictionary dictionary];
  for (NSString *source in added) {
    if ([added[source] isSubsetOfSet:_final[source] ?: [NSSet set]]) {
      return NO;
    }
    NSMutableSet *names = [_final[source] mutableCopy] ?: [NSMutableSet set];
    [names unionSet:added[source]];
    if (!SRMakeFinal(source, names)) {
      return NO;
    }
    _final[source] = names;
  }
  return YES;
}

- (NSArray<NSString *> *)changedIn:(SRModule *)module since:(NSDate *)linked {
  NSDictionary<NSString *, NSString *> *loaded = [NSDictionary dictionaryWithObjects:[_built valueForKey:@"loaded"] forKeys:[_built valueForKey:@"source"]];
  return [module.sources filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *source, id bindings) {
    NSString *object = loaded[source];
    return [SRModified(source) compare:[object isKindOfClass:NSString.class] ? SRModified(object) : linked] == NSOrderedDescending;
  }]];
}

// When a source was last compiled without a diagnostic. The compiler leaves an object file that would come out the same as
// it is, but always writes the diagnostics' file next to it.
static NSDate *CompiledAt(NSString *object) {
  NSString *diagnostics = [object.stringByDeletingPathExtension stringByAppendingPathExtension:@"dia"];
  NSDate *built = object ? SRModified(object) : nil, *said = object ? SRModified(diagnostics) : nil;
  BOOL silent = [NSFileManager.defaultManager attributesOfItemAtPath:diagnostics error:nil].fileSize <= EMPTY_DIAGNOSTICS;
  return said && silent && [said compare:built] == NSOrderedDescending ? said : built;
}

- (BOOL)generated:(NSString *)source {
  NSString *derived = _builds.firstObject.folders[@"derived"];
  return derived && [AbsolutePath(source) hasPrefix:[derived stringByAppendingString:@"/"]];
}

- (NSArray<NSString *> *)changedSince:(NSDate *)started rebuilt:(NSMutableArray<NSDictionary *> *)rebuilt {
  NSMutableArray<NSString *> *sources = [NSMutableArray array];
  NSDate *oldest = [_builds valueForKeyPath:@"@min.began"];
  _edited = NO;
  for (NSDictionary *file in _built) {
    NSString *source = file[@"source"], *object = file[@"object"], *loaded = file[@"loaded"];
    NSDate *edited = SRModified(source), *built = object ? SRModified(object) : nil, *current = loaded ? SRModified(loaded) : CompiledAt(object);
    if (!edited || ![source.pathExtension isEqualToString:@"swift"]) {
      continue;
    }
    BOOL unsure = oldest && [edited compare:oldest] == NSOrderedDescending && ![self generated:source];
    if (!unsure && built && [built compare:loaded ? current : started] == NSOrderedDescending && [built compare:edited] != NSOrderedAscending) {
      NSString *copy = [self newObjectFor:source];
      [NSFileManager.defaultManager copyItemAtPath:object toPath:copy error:nil];
      [rebuilt addObject:[self entryFor:source object:copy started:started]];
    } else if (current && ((unsure && !loaded) || [edited compare:current] == NSOrderedDescending)) {
      _edited = _edited || [edited compare:current] == NSOrderedDescending;
      [sources addObject:source];
    }
  }
  NSArray<NSString *> *added = [self addedSince:started];
  _edited = _edited || rebuilt.count || added.count;
  return [sources arrayByAddingObjectsFromArray:added];
}

// Files that appeared next to the app's since then, or since the project was recorded.
- (NSArray<NSString *> *)addedSince:(NSDate *)started {
  NSSet<NSString *> *known = [NSSet setWithArray:[_built valueForKey:@"source"]];
  NSMutableArray<NSString *> *added = [NSMutableArray array];
  for (NSString *directory in [NSSet setWithArray:[known.allObjects valueForKey:@"stringByDeletingLastPathComponent"]]) {
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
      NSString *path = [directory stringByAppendingPathComponent:name];
      if (![name.pathExtension isEqualToString:@"swift"] || [name hasPrefix:@"."] || [known containsObject:path] || [self generated:path]) {
        continue;
      }
      NSDate *changed = nil;   // or renamed, which leaves the date of its contents
      [[NSURL fileURLWithPath:path] getResourceValue:&changed forKey:NSURLAttributeModificationDateKey error:nil];
      if ([changed compare:started] == NSOrderedDescending || [_recording lacks:path]) {
        [added addObject:path];
      }
    }
  }
  return added;
}

// A file as the build spells its path: it may be there through a symbolic link.
- (NSString *)sourceFor:(NSString *)path {
  NSString *error;
  NSArray<NSString *> *compiled = _command ? [self moduleFor:nil error:&error].sources : nil;
  for (NSString *source in [[_built valueForKey:@"source"] arrayByAddingObjectsFromArray:compiled ?: @[]]) {
    if ([source.lastPathComponent isEqualToString:path.lastPathComponent] && [AbsolutePath(source) isEqualToString:path]) {
      return source;
    }
  }
  return path;
}

- (BOOL)lacksSwift {
  return _built.count && !_command && !_recording && ![[_built valueForKeyPath:@"source.pathExtension"] containsObject:@"swift"];
}

- (int)nothingChanged {
  if (gJSON) {
    PrintJSON(@{ @"files" : @[] });
    return kOK;
  }
  NSString *touched = _recording.touchedAgain;
  Print(_recording ? @"Nothing changed since the last build or reload." : @"Nothing changed in the app's Swift files since the last build or reload.");
  if (touched) {
    Print([NSString stringWithFormat:@"%@ changed during each of the last two builds: if you edited it, run `skyroom build` and `skyroom relaunch %d`.", touched, _pid]);
  }
  return kOK;
}

- (int)reload {
  NSDate *began = NSDate.date;
  NSString *error = nil;
  NSDictionary *refusal = nil;
  NSDictionary *info = [self call:@"info" with:nil error:&refusal];
  if (!info) {
    return FailWith(refusal, nil);
  }
  _built = info[@"files"];
  _pid = [info[@"pid"] intValue];
  _erasing = [info[@"erasing"] boolValue];
  NSDate *started = [NSDate dateWithTimeIntervalSince1970:[info[@"started"] doubleValue]];
  NSString *app = AbsolutePath(info[@"app"] ?: @"/");
  _builds = _command ? nil : [SRRecording.all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRecording *recording, id bindings) {
    return [recording builds:app];
  }]];
  _recording = [_builds filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"products != nil"]].firstObject;
  NSString *other = [_recording changedBesidesSwiftSince:started];
  if (other) {
    return [self rebuildBecause:@[ other ]];
  }
  if (self.lacksSwift) {
    return FailWith(Error(@"needs_relaunch", @"there are no Swift files to reload in this app: build it again as it was built, then run `skyroom relaunch %d`", _pid), nil);
  }
  _directory = SRLaunchDirectory(_pid, started);
  NSString *names = [_directory stringByAppendingPathComponent:@"final.plist"];
  _count = [NSFileManager.defaultManager contentsOfDirectoryAtPath:_directory error:nil].count;
  if (!_final) {
    NSDictionary<NSString *, NSArray *> *saved = [NSDictionary dictionaryWithContentsOfFile:names];
    _final = [NSMutableDictionary dictionary];
    for (NSString *source in saved) {
      _final[source] = [NSMutableSet setWithArray:saved[source]];
    }
  }

  NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
  NSMutableArray<NSString *> *sources = [NSMutableArray array];
  for (NSString *file in _files) {
    if (![file.pathExtension isEqualToString:@"swift"]) {
      return Fail(@"%@ can't be reloaded, only Swift files can", file.lastPathComponent);
    }
    [sources addObject:[self sourceFor:file]];
  }
  if (!_files && _command) {
    SRModule *module = [self moduleFor:nil error:&error];
    if (!module) {
      return Fail(@"%@", error);
    }
    [sources setArray:[self changedIn:module since:SRModified([NSBundle bundleWithPath:info[@"app"]].executablePath)]];
  } else if (!_files) {
    [sources setArray:[self changedSince:started rebuilt:entries]];
  }
  if (!sources.count && !entries.count) {
    if (!_built.count && !_command) {
      return Fail(@"the app has no list of the files it was built from: pass the changed files, and the command that compiles it with --command");
    }
    return [self nothingChanged];
  }
  NSMutableOrderedSet<NSString *> *compiled = [NSMutableOrderedSet orderedSetWithArray:sources];
  NSArray<NSDictionary *> *rebuilt = entries;
  NSMutableArray<NSDictionary *> *again = [NSMutableArray array];
  NSDictionary *answer = nil;
  NSDate *compiling = NSDate.date;
  NSTimeInterval spent = 0;
  for (;;) {
    NSArray<NSDictionary *> *objects = [self compile:compiled.array started:started error:&error];
    spent = -compiling.timeIntervalSinceNow;
    if (!objects) {
      return Fail(@"not reloaded, the app goes on as it was:\n%@", [error stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]);
    }
    for (;;) {
      NSArray *all = [[rebuilt arrayByAddingObjectsFromArray:objects] arrayByAddingObjectsFromArray:again];
      answer = [self call:@"load:" with:@{ @"objects" : all } error:&refusal];
      if (!answer) {
        return FailWith(refusal, nil);
      }
      if (![answer[@"again"] count]) {
        break;
      }
      for (NSString *object in answer[@"again"]) {
        [again addObject:@{ @"object" : object }];
      }
    }
    NSMutableOrderedSet<NSString *> *dependents = [NSMutableOrderedSet orderedSetWithArray:answer[@"dependents"] ?: @[]];
    [dependents minusOrderedSet:compiled];
    if (dependents.count) {
      [compiled unionOrderedSet:dependents];
    } else if (![self finalize:answer[@"incompatible"] in:objects]) {
      break;
    }
  }
  if (answer[@"incompatible"]) {
    return [self refuse:answer[@"incompatible"] because:answer[@"reason"]];
  }
  if (answer[@"unresolved"]) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *symbol in answer[@"unresolved"]) {
      [names addObject:SRDemangle(symbol)];
    }
    NSString *lacks = [@"the app doesn't have " stringByAppendingString:[names componentsJoinedByString:@", "]];
    return _recording ? [self rebuildBecause:@[ lacks ]] : Fail(@"not reloaded, the app goes on as it was: %@", lacks);
  }
  NSMutableDictionary *saved = [NSMutableDictionary dictionary];
  for (NSString *source in _final) {
    saved[source] = _final[source].allObjects;
  }
  [saved writeToFile:names atomically:YES];
  if (!_files && !_command && !_edited && [answer[@"compared"] boolValue] && ![answer[@"changed"] count] && ![answer[@"added"] count] && ![answer[@"fresh"] count]) {
    return [self nothingChanged];
  }
  [self report:answer files:[[rebuilt valueForKey:@"source"] arrayByAddingObjectsFromArray:compiled.array] took:-began.timeIntervalSinceNow compiling:spent];
  if (compiled.count && !gJSON) {
    Print(@"  only this run has it: build before you relaunch or test the app");
  }
  return kOK;
}

- (void)report:(NSDictionary *)answer files:(NSArray<NSString *> *)files took:(NSTimeInterval)took compiling:(NSTimeInterval)compiling {
  NSString *what = files.count > 5 ? [NSString stringWithFormat:@"%lu files", (unsigned long)files.count]
                                   : [[files valueForKey:@"lastPathComponent"] componentsJoinedByString:@", "];
  NSArray<NSString *> *changed = SRDeclarations([answer[@"changed"] arrayByAddingObjectsFromArray:answer[@"added"]], self.moduleNames);
  if (gJSON) {
    PrintJSON(@{ @"files" : files, @"ms" : @(lround(took * 1000)), @"compilerMs" : @(lround(compiling * 1000)), @"changed" : changed ?: @[],
                 @"needRelaunch" : SRDeclarations(answer[@"missed"], self.moduleNames) ?: @[],
                 @"startOver" : SRDeclarations(answer[@"fresh"], self.moduleNames) ?: @[] });
    return;
  }
  Print([NSString stringWithFormat:@"Reloaded %@ in %.2f s (compiler: %.2f s)", what, took, compiling]);
  if ([answer[@"compared"] boolValue]) {
    NSUInteger shown = MIN(changed.count, 12);
    NSString *more = changed.count > shown ? [NSString stringWithFormat:@" and %lu more", (unsigned long)(changed.count - shown)] : @"";
    Print(changed.count ? [NSString stringWithFormat:@"  changed: %@%@", [[changed subarrayWithRange:NSMakeRange(0, shown)] componentsJoinedByString:@", "], more]
                        : @"  no function changed");
  }
  if ([answer[@"missed"] count]) {
    Print([NSString stringWithFormat:@"  could not be replaced, build and relaunch to see them: %@", [SRDeclarations(answer[@"missed"], self.moduleNames) componentsJoinedByString:@", "]]);
  }
  NSMutableArray<NSString *> *renewed = [NSMutableArray array];
  for (NSString *symbol in answer[@"renewed"]) {
    [renewed addObject:SRTypeName(symbol)];
  }
  if (renewed.count) {
    Print([NSString stringWithFormat:@"  other stored properties, so its own state starts over: %@", [renewed componentsJoinedByString:@", "]]);
  }
  NSArray<NSString *> *fresh = SRDeclarations(answer[@"fresh"], self.moduleNames);
  if (fresh.count) {
    Print([NSString stringWithFormat:@"  starts over with a new initial value: %@", [fresh componentsJoinedByString:@", "]]);
  }
}

// ---------------------------------------------------------------- --watch
- (void)endWithApp {
  pid_t pid = _pid;
  dispatch_source_t end = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, _queue);
  dispatch_source_set_event_handler(end, ^{
    if (pid == self->_pid) {
      exit(Fail(@"the app quit"));
    }
    dispatch_source_cancel(end);
  });
  dispatch_resume(end);
}

- (int)watch {
  int status = [self reload];
  NSMutableSet<NSString *> *roots = [NSMutableSet set];
  for (NSString *source in _files ?: [[_built valueForKey:@"source"] arrayByAddingObjectsFromArray:_recording.inputs ?: @[]]) {
    [roots addObject:source.stringByDeletingLastPathComponent];
  }
  [roots addObjectsFromArray:[_recording.projectFiles valueForKey:@"stringByDeletingLastPathComponent"] ?: @[]];
  if (!roots.count || self.lacksSwift) {
    return status;
  }
  _queue = dispatch_queue_create("skyroom.reload", NULL);
  FSEventStreamContext context = {.info = (__bridge void *)self};
  FSEventStreamRef stream = FSEventStreamCreate(NULL, OnFiles, &context, (__bridge CFArrayRef)roots.allObjects, kFSEventStreamEventIdSinceNow, 0.05,
                                                kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer);
  FSEventStreamSetDispatchQueue(stream, _queue);
  FSEventStreamStart(stream);
  [self endWithApp];
  Print(@"Watching for changes; Ctrl-C ends it.");
  fflush(stdout);
  dispatch_main();
}

- (BOOL)concernedBy:(NSString *)path {
  if ([path.pathExtension isEqualToString:@"swift"] || [_recording.projectFiles containsObject:path]) {
    return YES;
  }
  for (NSString *input in _recording.inputs) {
    if ([path isEqualToString:input] || [path hasPrefix:[input stringByAppendingString:@"/"]]) {
      return YES;
    }
  }
  return NO;
}

static void OnFiles(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[]) {
  SRReloader *self = (__bridge SRReloader *)info;
  for (size_t i = 0; i < count; i++) {
    BOOL dropped = flags[i] & kFSEventStreamEventFlagMustScanSubDirs;   // also for what a build writes, which would fail again
    if ((dropped && !self->_failed) || [self concernedBy:((__bridge NSArray *)paths)[i]]) {
      pid_t before = self->_pid;
      [self reload];
      if (self->_pid != before) {
        [self endWithApp];
      }
      fflush(stdout);
      return;
    }
  }
}
@end

static int Reload(NSMutableDictionary *options, NSMutableArray<NSString *> *rest) {
  if (gJSON && options[@"watch"]) {
    return Usage();
  }
  SRReloader *reloader = [[SRReloader alloc] init];
  reloader->_app = rest[0];
  reloader->_profile = options[@"profile"];
  reloader->_command = options[@"command"];
  NSMutableArray<NSString *> *files = [NSMutableArray array];
  for (NSString *file in [rest subarrayWithRange:NSMakeRange(1, rest.count - 1)]) {
    NSString *path = AbsolutePath(file);
    if (access(path.fileSystemRepresentation, R_OK)) {
      return Fail(@"cannot read %@", file);
    }
    [files addObject:path];
  }
  reloader->_files = files.count ? files : nil;
  return options[@"watch"] ? [reloader watch] : [reloader reload];
}
const Command ReloadCommand = {
  .name = @"reload",
  .does = @"put edited Swift files into a running app",
  .synopsis = @"[options] <pid | app> [<file.swift>...]",
  .help = @"Compile the Swift files that changed since the app was built (or these) the way its last Xcode build did, and put them into the running app, which keeps its state and draws again. An app from `skyroom build` is built and started again when a change can't be reloaded.",
  .options = OPTIONS(PROFILE_OPTION,
                     { @"--watch", nil, @"watch", @"again on every change" },
                     { @"--command", @"<swiftc command>", @"command", @"how an app that Xcode didn't build is compiled" }),
  .least = 1,
  .most = kAny,
  .run = Reload,
};
