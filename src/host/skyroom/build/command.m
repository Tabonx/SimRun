// skyroom build: which way to build, xcodebuild when the project itself changed, and what came of it.
#import "build.h"
#import <CommonCrypto/CommonDigest.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/un.h>

static NSString *OwnExecutable(void) {
  char path[PATH_MAX], real[PATH_MAX];
  uint32_t length = sizeof path;
  _NSGetExecutablePath(path, &length);
  return @(realpath(path, real) ?: path);
}

static BOOL Address(SRRecording *recording, struct sockaddr_un *address) {
  *address = (struct sockaddr_un){.sun_family = AF_UNIX};
  return strlcpy(address->sun_path, [recording.folder stringByAppendingPathComponent:@"socket"].fileSystemRepresentation, sizeof address->sun_path) < sizeof address->sun_path;
}

static int ConnectBuilder(SRRecording *recording) {
  struct sockaddr_un address;
  int fd = Address(recording, &address) ? socket(AF_UNIX, SOCK_STREAM, 0) : -1;
  if (fd >= 0 && connect(fd, (struct sockaddr *)&address, sizeof address)) {
    close(fd);
    return -1;
  }
  return fd;
}

// The process that keeps the build service; it can be asked at once, for its socket is made here.
static void StartBuilder(SRRecording *recording) {
  struct sockaddr_un address;
  if (!Address(recording, &address)) {
    return;
  }
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  unlink(address.sun_path);
  if (bind(fd, (struct sockaddr *)&address, sizeof address) || listen(fd, 8)) {
    return;
  }
  posix_spawn_file_actions_t files;
  posix_spawnattr_t attributes;
  posix_spawn_file_actions_init(&files);
  posix_spawn_file_actions_adddup2(&files, fd, 0);
  posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0);
  posix_spawn_file_actions_addopen(&files, 2, [recording.folder stringByAppendingPathComponent:@"builder.log"].fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  posix_spawnattr_init(&attributes);
  posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID);
  extern char **environ;
  char *argv[] = {"skyroom", "build-server", (char *)recording.folder.fileSystemRepresentation, NULL};
  pid_t pid;
  posix_spawn(&pid, OwnExecutable().fileSystemRepresentation, &files, &attributes, argv, environ);
  posix_spawn_file_actions_destroy(&files);
  posix_spawnattr_destroy(&attributes);
  close(fd);
}

static NSDictionary *AskBuilder(SRRecording *recording) {
  for (int attempt = 0; attempt < 2; attempt++) {
    int fd = ConnectBuilder(recording);
    if (fd < 0) {
      StartBuilder(recording);
      fd = ConnectBuilder(recording);
    }
    if (fd < 0) {
      break;
    }
    NSData *answer = write(fd, "b", 1) == 1 ? [[[NSFileHandle alloc] initWithFileDescriptor:fd] readDataToEndOfFile] : nil;
    close(fd);
    if (answer.length) {   // none: it ended just now, for it had nothing to do
      return [NSJSONSerialization JSONObjectWithData:answer options:0 error:nil];
    }
  }
  return @{ @"problem" : @"the process that keeps the build service doesn't start" };
}

static void EndBuilder(SRRecording *recording) {
  int fd = ConnectBuilder(recording);
  char end;
  if (fd >= 0) {
    write(fd, "q", 1);
    read(fd, &end, 1);
    close(fd);
  }
}

// ---------------------------------------------------------------- xcodebuild
static NSString *LineOf(NSDictionary *diagnostic) {
  NSString *place = diagnostic[@"path"] ? [diagnostic[@"path"] stringByAppendingString:@":"] : @"";
  for (NSString *key in @[ @"line", @"column" ]) {
    place = diagnostic[key] ? [place stringByAppendingFormat:@"%@:", diagnostic[key]] : place;
  }
  return [NSString stringWithFormat:@"%@%@%@: %@", place, place.length ? @" " : @"", diagnostic[@"kind"], diagnostic[@"message"]];
}

// Whether `line` is none of those `seen`, of which it is one from now on. A set of the lines themselves would be slow with thousands of
// them: the hash of a long NSString leaves out most of its characters, and that of an NSDictionary is only its count.
static BOOL IsNew(NSString *line, NSMutableSet<NSData *> *seen) {
  NSData *text = [line dataUsingEncoding:NSUTF8StringEncoding];
  NSMutableData *digest = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(text.bytes, (CC_LONG)text.length, digest.mutableBytes);
  NSUInteger before = seen.count;
  [seen addObject:digest];
  return seen.count > before;
}

static NSArray<NSDictionary *> *DiagnosticsIn(NSString *log) {
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  NSMutableSet<NSData *> *seen = [NSMutableSet set];
  NSRegularExpression *line = [NSRegularExpression regularExpressionWithPattern:@"^(?:(/.*?):(?:(\\d+):(?:(\\d+):)?)? |(?:xcodebuild|ld|clang|clang\\+\\+): )?(error|warning): (.*)$"
                                                                        options:NSRegularExpressionAnchorsMatchLines
                                                                          error:nil];
  for (NSTextCheckingResult *match in [line matchesInString:log options:0 range:NSMakeRange(0, log.length)]) {
    NSString * (^part)(NSUInteger) = ^(NSUInteger i) {
      return [match rangeAtIndex:i].location == NSNotFound ? nil : [log substringWithRange:[match rangeAtIndex:i]];
    };
    NSMutableDictionary *diagnostic = [@{ @"kind" : part(4), @"message" : part(5) } mutableCopy];
    diagnostic[@"path"] = part(1);
    diagnostic[@"line"] = part(2) ? @(part(2).integerValue) : nil;
    diagnostic[@"column"] = part(3) ? @(part(3).integerValue) : nil;
    if (IsNew(LineOf(diagnostic), seen)) {
      [found addObject:diagnostic];
    }
  }
  return SRExplainLinker(found, log);
}

// Those of xcodebuild, which says what isn't trusted but not what to do, and names a plugin only as a step that failed.
static NSArray<NSDictionary *> *DiagnosticsOfXcodebuild(NSString *log) {
  NSMutableString *said = [log mutableCopy];
  NSDictionary<NSString *, NSString *> *advice = @{
    @"^\tValidate plug-in (“.*”) in package (“.*”)$" : @"error: Plugin $1 from package $2 must be enabled before it can be used. If you trust it, pass -skipPackagePluginValidation",
    @"(: error: Macro “.*” must be enabled before it can be used)$" : @"$1. If you trust it, pass -skipMacroValidation",
  };
  for (NSString *pattern in advice) {
    NSRegularExpression *line = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionAnchorsMatchLines error:nil];
    [line replaceMatchesInString:said options:0 range:NSMakeRange(0, said.length) withTemplate:advice[pattern]];
  }
  return DiagnosticsIn(said);
}

// The end of its log without the environment of each script.
static NSString *EndOf(NSString *log) {
  NSPredicate *useful = [NSPredicate predicateWithFormat:@"NOT SELF BEGINSWITH '    export '"];
  NSArray<NSString *> *lines = [[log componentsSeparatedByString:@"\n"] filteredArrayUsingPredicate:useful];
  return [[lines subarrayWithRange:NSMakeRange(lines.count - MIN(lines.count, 30), MIN(lines.count, 30))] componentsJoinedByString:@"\n"];
}

static NSDictionary *RunXcodebuild(SRRecording *recording) {
  NSString *recorder = [recording.folder stringByAppendingPathComponent:SRRecorderName];
  NSString *log = [recording.folder stringByAppendingPathComponent:@"xcodebuild.log"];
  [NSFileManager.defaultManager removeItemAtPath:recorder error:nil];
  [NSFileManager.defaultManager createSymbolicLinkAtPath:recorder withDestinationPath:OwnExecutable() error:nil];
  NSDictionary *before = recording.messages ? recording.project : nil;
  [recording forget];
  NSDate *started = NSDate.date;
  NSMutableArray<NSString *> *command = [NSMutableArray arrayWithObject:@"/usr/bin/xcodebuild"];
  [command addObjectsFromArray:recording.arguments];
  [command removeObject:@"-quiet"];   // only errors and warnings are printed anyway, and the log tells how scripts ran
  NSMutableDictionary<NSString *, NSString *> *environment = [NSProcessInfo.processInfo.environment mutableCopy];
  environment[@"SWBBUILDSERVICE_PATH"] = recorder;
  environment[@"SWIFT_DETERMINISTIC_HASHING"] = @"1";   // else xcodebuild orders the project's files in another way each time and plans again
  int status = SRRunLogged(command, recording.directory, environment, log);
  BOOL lacksTestRun = status && [recording.arguments containsObject:@"build-for-testing"];   // xcodebuild itself writes it, at the end
  if (!lacksTestRun) {
    [recording finishSince:started before:before];
  }
  if (status && !recording.messages) {
    [recording failed];
  }
  NSString *said = [NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:nil] ?: @"";
  NSArray<NSDictionary *> *diagnostics = DiagnosticsOfXcodebuild(said);
  BOOL explained = [[diagnostics valueForKey:@"kind"] containsObject:@"error"];
  BOOL picked = [said rangeOfString:@"\\*\\* (TEST )?BUILD \\w+ \\*\\*" options:NSRegularExpressionSearch].location != NSNotFound;   // else it never got as far as a build
  return @{ @"status" : @(status != 0), @"diagnostics" : diagnostics, @"log" : log, @"picked" : @(picked),
            @"failed" : status && !explained ? @[ EndOf(said) ] : @[] };
}

// ---------------------------------------------------------------- the command
// Those of the scheme that run `when`, all of them even if one fails. NO if one did. Adds what they said.
static BOOL RunScripts(SRRecording *recording, NSArray<NSString *> *when, BOOL failed, NSMutableArray<NSDictionary *> *diagnostics) {
  NSString *log = [recording.folder stringByAppendingPathComponent:@"script.log"];
  BOOL ok = YES;
  for (NSDictionary *script in recording.scripts) {
    if (![when containsObject:script[@"when"]] || SRStopped) {
      continue;
    }
    int status = SRRunScript(script, failed, log);
    NSArray<NSDictionary *> *said = DiagnosticsIn([NSString stringWithContentsOfFile:log encoding:NSUTF8StringEncoding error:nil] ?: @"");
    [diagnostics addObjectsFromArray:said];
    if (status) {
      ok = NO;
      NSArray<NSString *> *why = [[said valueForKey:@"kind"] containsObject:@"error"] ? @[] : LogTail(log, 30, NULL);
      NSString *message = [NSString stringWithFormat:@"the scheme's script '%@' failed", script[@"title"]];
      [diagnostics addObject:@{ @"kind" : @"error", @"message" : [[@[ message ] arrayByAddingObjectsFromArray:why] componentsJoinedByString:@"\n"] }];
    }
  }
  return ok && !SRStopped;
}

NSDictionary *SRBuild(SRRecording *recording) {
  NSDate *began = NSDate.date;
  SRStopped = 0;
  int lock = open([recording.folder stringByAppendingPathComponent:@"lock"].fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0600);
  flock(lock, LOCK_EX);
  recording = [SRRecording recordingOf:recording.arguments in:recording.directory];   // another one may have built while we waited
  [recording beginsAt:began];
  NSString *reason = recording.outdated;
  NSMutableArray<NSDictionary *> *said = [NSMutableArray array];
  NSDictionary<NSString *, NSDictionary *> *written = recording.written;
  NSDictionary *result = nil;
  if (!reason && !RunScripts(recording, @[ @"before" ], NO, said)) {
    result = @{ @"status" : @1, @"diagnostics" : @[], @"failed" : @[] };
  } else if (!reason && recording.scripts.count) {
    reason = recording.outdated;
  }
  if (!reason && !result) {
    result = AskBuilder(recording);
    reason = result[@"problem"];
    BOOL failed = [result[@"status"] intValue] != 0;
    if (!reason && !RunScripts(recording, failed ? @[ @"always" ] : @[ @"after", @"always" ], failed, said)) {
      result = @{ @"status" : @1, @"diagnostics" : result[@"diagnostics"], @"failed" : result[@"failed"] };
    }
  }
  if (reason) {
    EndBuilder(recording);
    result = RunXcodebuild(recording);
    if (!recording.outdated) {
      StartBuilder(recording);
    }
  }
  if (recording.ended || [result[@"picked"] boolValue]) {   // not a typo in the scheme
    [recording used];
  }
  if (![result[@"status"] intValue]) {
    [recording builtSince:began written:written];
    if (recording.products.length) {
      Ask(@{ @"action" : @"built", @"products" : recording.products }, NO, 2, nil);
    }
  }
  close(lock);
  NSMutableDictionary *answer = [result mutableCopy];
  answer[@"seconds"] = @(-began.timeIntervalSinceNow);
  answer[@"xcodebuild"] = reason;
  answer[@"diagnostics"] = reason ? result[@"diagnostics"] : [result[@"diagnostics"] arrayByAddingObjectsFromArray:said];
  return answer;
}

void SRPrintDiagnostics(NSDictionary *result) {
  NSMutableArray<NSString *> *lines = [NSMutableArray array];
  NSMutableSet<NSData *> *seen = [NSMutableSet set];
  BOOL explained = NO;
  for (NSDictionary *diagnostic in result[@"diagnostics"]) {
    BOOL error = [diagnostic[@"kind"] isEqual:@"error"];
    NSString *line = LineOf(diagnostic);
    if ((error || ![diagnostic[@"path"] containsString:@"/SourcePackages/"]) && IsNew(line, seen)) {
      [lines addObject:line];
    }
    explained = explained || error;
  }
  for (NSString *said in explained ? @[] : result[@"failed"]) {
    if (IsNew(said, seen)) {
      [lines addObject:said];
    }
  }
  if (lines.count) {
    Print([lines componentsJoinedByString:@"\n"]);
  }
}

// Whether arguments[i] belongs to the option before it, such as -derivedDataPath build. Most options of xcodebuild take no value.
static BOOL IsValue(NSArray<NSString *> *arguments, NSUInteger i) {
  NSArray<NSString *> *named = @[ @"-scheme", @"-target", @"-configuration", @"-derivedDataPath", @"-archivePath", @"-testPlan", @"-clonedSourcePackagesDirPath", @"-packageCachePath" ];
  return i && [named containsObject:arguments[i - 1]];
}

static NSIndexSet *Actions(NSArray<NSString *> *arguments) {
  return [arguments indexesOfObjectsPassingTest:^BOOL(NSString *argument, NSUInteger i, BOOL *stop) {
    return [@[ @"build", @"build-for-testing" ] containsObject:argument] && !IsValue(arguments, i);
  }];
}

// What xcodebuild can do and the service alone can't.
static NSString *Unsupported(NSArray<NSString *> *arguments) {
  NSSet *actions = [NSSet setWithObjects:@"test", @"test-without-building", @"archive", @"analyze", @"install", @"installsrc", @"installapi", @"clean", @"docbuild", nil];
  for (NSUInteger i = 0; i < arguments.count; i++) {
    BOOL value = i && [arguments[i - 1] hasPrefix:@"-"];
    if ((!IsValue(arguments, i) && [actions containsObject:arguments[i]]) || [arguments[i] isEqualToString:@"-resultBundlePath"]) {
      return [NSString stringWithFormat:@"skyroom build only builds (build, build-for-testing), use xcodebuild for %@", arguments[i]];
    }
    if (!value && arguments[i].pathExtension.length && !access(arguments[i].fileSystemRepresentation, F_OK)) {
      return [NSString stringWithFormat:@"skyroom build takes xcodebuild's arguments, such as -project and -scheme, not %@. Build what isn't an Xcode project with its own tool, "
                                        @"such as `dotnet build`, then `skyroom run` the .app", arguments[i].lastPathComponent];
    }
  }
  return nil;
}

static int Build(NSMutableDictionary *options, NSMutableArray<NSString *> *arguments) {
  NSString *here = NSFileManager.defaultManager.currentDirectoryPath, *problem = Unsupported(arguments);
  if (problem) {
    return FailWith(Error(@"usage", @"%@", problem), nil);
  }
  BOOL onlyActions = Actions(arguments).count == arguments.count;
  SRRecording *last = !onlyActions ? nil : [SRRecording.all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRRecording *other, id bindings) {
    return [other.directory isEqualToString:here] || (other.root && [[AbsolutePath(here) stringByAppendingString:@"/"] hasPrefix:[AbsolutePath(other.root) stringByAppendingString:@"/"]]);
  }]].firstObject;
  if (last && arguments.count) {   // another action for what was built here
    NSIndexSet *actions = Actions(last.arguments);
    NSMutableArray<NSString *> *all = [last.arguments mutableCopy];
    [all removeObjectsAtIndexes:actions];
    [all replaceObjectsInRange:NSMakeRange(actions.count ? actions.firstIndex : 0, 0) withObjectsFromArray:arguments];
    last = [SRRecording recordingOf:all in:last.directory];
  }
  SRRecording *recording = last ?: arguments.count ? [SRRecording recordingOf:arguments in:here] : nil;
  if (!recording) {
    return FailWith(Error(@"usage", @"nothing was built here with skyroom yet: pass xcodebuild's arguments the first time, as in\n"
                                    @"  skyroom build -project App.xcodeproj -scheme App -destination 'generic/platform=iOS Simulator' ARCHS=arm64"), nil);
  }
  NSDictionary *result = SRBuild(recording);
  BOOL failed = [result[@"status"] intValue] != 0;
  NSString *seconds = [NSString stringWithFormat:@"%.1f s", [result[@"seconds"] doubleValue]];
  if (gJSON) {
    NSMutableDictionary *answer = [@{ @"status" : failed ? @"failed" : @"succeeded", @"ms" : @(lround([result[@"seconds"] doubleValue] * 1000)),
                                      @"diagnostics" : result[@"diagnostics"], @"output" : result[@"failed"], @"products" : recording.products ?: @"" } mutableCopy];
    answer[@"xcodebuild"] = result[@"xcodebuild"];
    answer[@"log"] = result[@"log"];
    PrintJSON(answer);
    return failed ? kFailed : kOK;
  }
  SRPrintDiagnostics(result);
  NSString *how = result[@"xcodebuild"] ? [NSString stringWithFormat:@" with xcodebuild, for %@ (log: %@)", result[@"xcodebuild"], result[@"log"]] : @"";
  Print([NSString stringWithFormat:@"%@ %@%@.", failed ? @"The build failed after" : @"Built in", seconds, how]);
  return failed ? kFailed : kOK;
}
const Command BuildCommand = {
  .name = @"build",
  .does = @"build as xcodebuild does, in a fraction of the time",
  .synopsis = @"[<xcodebuild arguments>]",
  .help = @"Build as xcodebuild does with these arguments (build or build-for-testing), but only once with xcodebuild itself: after that Xcode's build service is asked directly, which takes a fraction of the time. Prints errors and warnings only. Without arguments: what was last built in this directory. With only an action, such as build-for-testing: that action, with the other arguments of the last build here.",
  .most = kAny,
  .passesAll = YES,
  .run = Build,
};
