#import "build.h"
#import "../test/testtarget.h"
#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <sys/stat.h>

NSString *SRServicePath(void) {
  return [[TestTarget developerDirectory].stringByDeletingLastPathComponent
      stringByAppendingPathComponent:@"SharedFrameworks/SwiftBuild.framework/Versions/A/PlugIns/SWBBuildService.bundle/Contents/MacOS/SWBBuildService"];
}

static NSString *Digest(NSString *path) {
  NSData *data = [NSData dataWithContentsOfFile:path];
  uint8_t digest[CC_SHA256_DIGEST_LENGTH];
  CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
  return [[NSData dataWithBytes:digest length:sizeof digest] base64EncodedStringWithOptions:0];
}

static NSDate *Changed(NSString *path) {
  struct stat info;
  return stat(path.fileSystemRepresentation, &info) ? nil : [NSDate dateWithTimeIntervalSince1970:info.st_ctimespec.tv_sec + info.st_ctimespec.tv_nsec / 1e9];
}

static NSArray<NSString *> *Names(NSString *directory) {
  NSArray<NSString *> *all = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil];
  return [[all filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"NOT SELF BEGINSWITH '.'"]] sortedArrayUsingSelector:@selector(compare:)];
}

static NSString *State(NSString *path) {
  return [Names(path) componentsJoinedByString:@"/"] ?: Digest(path);
}

static NSString *During(NSString *path) {
  return [path.lastPathComponent stringByAppendingString:@" changed during the last build"];
}

static NSString *Real(NSString *path) {
  char real[PATH_MAX];
  return realpath(path.fileSystemRepresentation, real) ? @(real) : path.stringByStandardizingPath;
}

static NSArray<NSString *> *Manifests(NSString *root) {
  return [Names(root) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'Package' AND pathExtension IN {'swift', 'resolved'}"]] ?: @[];
}

static id Object(NSString *cache, NSString *kind, NSString *signature) {
  NSData *data = [NSData dataWithContentsOfFile:[cache stringByAppendingFormat:@"/%@/%@-json", kind, signature]];
  return data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

static void CollectFiles(NSDictionary *group, NSString *parent, NSString *root, NSMutableSet<NSString *> *files) {
  NSString *path = group[@"path"] ?: @"", *tree = group[@"sourceTree"];
  if ([path containsString:@"$("] || !([tree isEqual:@"<group>"] || [tree isEqual:@"<absolute>"] || [tree isEqual:@"SOURCE_ROOT"])) {
    return;
  }
  path = path.absolutePath ? path : [[tree isEqual:@"<group>"] ? parent : root stringByAppendingPathComponent:path];
  if (![group[@"type"] isEqual:@"file"]) {
    for (NSDictionary *child in group[@"children"]) {
      CollectFiles(child, path, root, files);
    }
  } else {
    [files addObject:Real(path)];
  }
}

// The names in `directory` and in the folders in it that the project knows nothing about: a file there can be a new one.
static void List(NSString *directory, NSSet<NSString *> *known, BOOL deep, NSString *except, NSMutableDictionary<NSString *, NSArray *> *listings) {
  if (listings[directory]) {
    return;
  }
  NSArray<NSString *> *names = Names(directory);
  listings[directory] = names;
  for (NSString *name in deep ? names : @[]) {
    NSString *path = [directory stringByAppendingPathComponent:name];
    BOOL folder = NO;
    if (![known containsObject:path] && ![path isEqualToString:except] && [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&folder] && folder) {
      List(path, known, YES, except, listings);
    }
  }
}

// An .xcconfig file and those it includes, also one that isn't there yet.
static void AddSettings(NSString *file, NSMutableDictionary<NSString *, NSString *> *contents) {
  if (contents[file]) {
    return;
  }
  contents[file] = Digest(file);
  NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] ?: @"";
  NSRegularExpression *include = [NSRegularExpression regularExpressionWithPattern:@"^\\s*#include\\??\\s*\"(.+?)\"" options:NSRegularExpressionAnchorsMatchLines error:nil];
  for (NSTextCheckingResult *match in [include matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
    NSString *name = [text substringWithRange:[match rangeAtIndex:1]];
    AddSettings(name.absolutePath ? name : [file.stringByDeletingLastPathComponent stringByAppendingPathComponent:name].stringByStandardizingPath, contents);
  }
}

@implementation SRRecording {
  NSDictionary *_state, *_session;
  NSArray<NSString *> *_touchedBefore;
}

- (NSString *)file:(NSString *)name {
  return [_folder stringByAppendingPathComponent:name];
}

- (void)readMessages {
  _messages = [NSDictionary dictionaryWithContentsOfFile:[self file:@"messages.plist"]];
  _session = _messages ? [NSJSONSerialization JSONObjectWithData:_messages[@"session"] options:0 error:nil] : nil;
  _request = _messages ? [NSJSONSerialization JSONObjectWithData:_messages[@"create"] options:0 error:nil][@"request"] : nil;
}

- (instancetype)initWithFolder:(NSString *)folder {
  self = [super init];
  _folder = folder;
  NSDictionary *command = [NSDictionary dictionaryWithContentsOfFile:[self file:@"command.plist"]];
  _arguments = command[@"arguments"];
  _directory = command[@"directory"];
  _began = SRModified([self file:@"built"]);
  _ended = SRModified([self file:@"used"]);
  _state = [NSDictionary dictionaryWithContentsOfFile:[self file:@"state.plist"]];
  if (_state) {
    [self readMessages];
  }
  return command ? self : nil;
}

+ (instancetype)recordingOf:(NSArray<NSString *> *)arguments in:(NSString *)directory {
  NSMutableArray<NSString *> *key = [@[ @"build", directory ] mutableCopy];
  for (NSString *name in @[ @"DEVELOPER_DIR", @"TOOLCHAINS", @"XCODE_XCCONFIG_FILE" ]) {
    [key addObject:NSProcessInfo.processInfo.environment[name] ?: @""];
  }
  NSString *folder = SRCacheDirectory([[key arrayByAddingObjectsFromArray:arguments] componentsJoinedByString:@"\n"]);
  [@{ @"arguments" : arguments, @"directory" : directory } writeToFile:[folder stringByAppendingPathComponent:@"command.plist"] atomically:NO];
  return [[self alloc] initWithFolder:folder];
}

+ (NSArray<SRRecording *> *)all {
  NSString *all = [NSTemporaryDirectory() stringByAppendingPathComponent:@"skyroom-reload"];
  NSMutableArray<SRRecording *> *recordings = [NSMutableArray array];
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:all error:nil]) {
    SRRecording *recording = [[SRRecording alloc] initWithFolder:[all stringByAppendingPathComponent:name]];
    if (recording.ended) {
      [recordings addObject:recording];
    }
  }
  return [recordings sortedArrayUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"ended" ascending:NO] ]];
}

// The project's files that aren't Swift, with those in folders such as asset catalogs, by when they changed.
- (NSDictionary<NSString *, NSDate *> *)changesOfInputs {
  NSMutableDictionary<NSString *, NSDate *> *changes = [NSMutableDictionary dictionary];
  for (NSString *input in _state[@"inputs"]) {
    changes[input] = SRModified(input);
    for (NSString *file in [input stringsByAppendingPaths:[NSFileManager.defaultManager enumeratorAtPath:input].allObjects ?: @[]]) {
      changes[file] = SRModified(file);
    }
  }
  return changes;
}

// The files that builds have written, with what is in them and when they last became another file: a build can write a file as it was.
- (NSDictionary<NSString *, NSDictionary *> *)written {
  NSDictionary<NSString *, NSDictionary *> *last = [NSDictionary dictionaryWithContentsOfFile:[self file:@"written.plist"]];
  NSMutableDictionary<NSString *, NSDictionary *> *written = [NSMutableDictionary dictionary];
  for (NSString *file in last) {
    NSString *digest = State(file);
    written[file] = [last[file][@"digest"] isEqual:digest] ? last[file] : @{ @"digest" : digest, @"changed" : @(SRModified(file).timeIntervalSince1970) };
  }
  return written;
}

- (BOOL)makes:(NSString *)file {
  for (NSString *output in _state[@"made"]) {
    if ([file isEqualToString:output] || [file hasPrefix:[output stringByAppendingString:@"/"]]) {
      return YES;
    }
  }
  return NO;
}

- (void)builtSince:(NSDate *)started written:(NSDictionary<NSString *, NSDictionary *> *)before {
  NSMutableDictionary<NSString *, NSDictionary *> *written = [before mutableCopy];
  NSDictionary<NSString *, NSDate *> *changes = self.changesOfInputs;
  for (NSString *file in changes) {
    NSString *digest = [changes[file] compare:started] == NSOrderedAscending ? nil : State(file);
    if (digest && ![before[file][@"digest"] isEqual:digest]) {
      BOOL made = [self makes:file];
      written[file] = @{ @"digest" : digest, @"made" : @(made), @"changed" : @((made ? NSDate.date : changes[file]).timeIntervalSince1970) };
    }
  }
  [written writeToFile:[self file:@"written.plist"] atomically:YES];
  [self keepStart:started];
}

- (void)keepStart:(NSDate *)started {
  NSString *new = [self file:@"built.new"];
  [NSData.data writeToFile:new atomically:NO];
  [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate : started } ofItemAtPath:new error:nil];
  rename(new.fileSystemRepresentation, [self file:@"built"].fileSystemRepresentation);
}

- (void)beginsAt:(NSDate *)started {
  if (!_began) {
    [self keepStart:started];
  }
}

- (void)used {
  [NSData.data writeToFile:[self file:@"used"] atomically:NO];
}

- (NSArray<NSString *> *)inputs {
  return _state[@"inputs"];
}

- (NSArray<NSString *> *)projectFiles {
  return [_state[@"project"][@"contents"] allKeys];
}

- (NSString *)root {
  NSString *container = _request[@"containerPath"];   // a package's is its folder
  return [@[ @"xcodeproj", @"xcworkspace" ] containsObject:container.pathExtension] ? container.stringByDeletingLastPathComponent : container;
}

- (NSString *)products {
  return _state[@"products"];
}

- (NSDictionary<NSString *, NSString *> *)folders {
  NSDictionary *arena = _request[@"parameters"][@"arenaInfo"], *destination = _request[@"parameters"][@"activeRunDestination"];
  return arena[@"buildProductsPath"] ? @{ @"products" : Real(arena[@"buildProductsPath"]), @"derived" : Real(arena[@"derivedDataPath"] ?: @"/"),
                                          @"platform" : [destination isKindOfClass:NSDictionary.class] ? destination[@"platform"] : @"" }
                                     : [NSDictionary dictionaryWithContentsOfFile:[self file:@"folders.plist"]];
}

- (BOOL)builds:(NSString *)app {
  NSDictionary<NSString *, NSString *> *folders = self.folders;
  NSString *products = [folders[@"products"] stringByAppendingString:@"/"], *platform = folders[@"platform"];
  return products && [app hasPrefix:products] && (!platform.length || [platform isEqualToString:[NSBundle bundleWithPath:app].infoDictionary[@"DTPlatformName"] ?: platform]);
}

- (NSString *)database {
  return [_session[@"cachePath"] stringByAppendingPathComponent:@"build.db"];
}

- (NSArray<NSDictionary *> *)scripts {
  return [NSArray arrayWithContentsOfFile:[self file:@"scripts.plist"]];
}

// The schemes of the recorded command's name that run something before or after a build.
- (NSDictionary<NSString *, NSXMLDocument *> *)schemesIn:(NSDictionary *)project {
  NSUInteger option = [_arguments indexOfObject:@"-scheme"];
  NSMutableDictionary<NSString *, NSXMLDocument *> *schemes = [NSMutableDictionary dictionary];
  NSString *name = option == NSNotFound || option + 1 >= _arguments.count ? nil : [_arguments[option + 1] stringByAppendingPathExtension:@"xcscheme"];
  for (NSString *file in project[@"contents"]) {
    NSXMLDocument *document = [file.lastPathComponent isEqualToString:name] ? [[NSXMLDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:file] options:0 error:nil] : nil;
    if ([document nodesForXPath:@"//BuildAction/*/ExecutionAction" error:nil].count) {
      schemes[file] = document;
    }
  }
  return schemes;
}

// The variables of this command that a build can depend on: all but those that only tell one terminal, login or agent from another.
static NSDictionary<NSString *, NSString *> *Variables(void) {
  NSMutableDictionary<NSString *, NSString *> *variables = [NSProcessInfo.processInfo.environment mutableCopy];
  [variables removeObjectsForKeys:@[
    @"_", @"SHLVL", @"OLDPWD", @"TERM_SESSION_ID", @"ITERM_SESSION_ID", @"WEZTERM_PANE", @"KITTY_WINDOW_ID", @"WINDOWID", @"TMUX", @"TMUX_PANE", @"STY",
    @"SECURITYSESSIONID", @"SSH_TTY", @"SSH_CLIENT", @"SSH_CONNECTION", @"XPC_SERVICE_NAME", @"__CFBundleIdentifier", @"VSCODE_IPC_HOOK_CLI",
    @"CLAUDE_PID", @"CLAUDE_EFFORT"
  ]];
  for (NSString *name in variables.allKeys) {
    for (NSString *agent in @[ @"ANTIGRAVITY_", @"CLAUDE_CODE_", @"CODEX_", @"OPENCODE_", @"T3CODE_", @"T3_ACP_" ]) {
      if ([name hasPrefix:agent]) {
        [variables removeObjectForKey:name];
      }
    }
  }
  return variables;
}

- (void)forget {
  [NSFileManager.defaultManager removeItemAtPath:[self file:@"scripts.plist"] error:nil];
  [NSFileManager.defaultManager removeItemAtPath:[self file:@"state.plist"] error:nil];
  [NSFileManager.defaultManager removeItemAtPath:[self file:@"messages.plist"] error:nil];
  [NSFileManager.defaultManager removeItemAtPath:[self file:@"failed"] error:nil];
  _touchedBefore = _state[@"touched"];
  _state = nil;
  _messages = nil;
}

- (void)failed {
  [NSData.data writeToFile:[self file:@"failed"] atomically:NO];
}

// The settings that xcodebuild reads itself; the service reads those of the project.
- (NSArray<NSString *> *)settingsFiles {
  NSMutableArray<NSString *> *files = [NSMutableArray array];
  NSString *environment = NSProcessInfo.processInfo.environment[@"XCODE_XCCONFIG_FILE"];
  NSUInteger option = [_arguments indexOfObject:@"-xcconfig"];
  if (environment.length) {
    [files addObject:environment];
  }
  if (option != NSNotFound && option + 1 < _arguments.count) {
    [files addObject:_arguments[option + 1]];
  }
  for (NSUInteger i = 0; i < files.count; i++) {
    files[i] = files[i].absolutePath ? files[i] : [_directory stringByAppendingPathComponent:files[i]];
  }
  return files;
}

// What xcodebuild makes its description of the project from: files by their contents, folders by the names in them.
- (NSDictionary *)project {
  NSString *cache = [_session[@"cachePath"] stringByAppendingPathComponent:@"PIFCache"];
  NSString *derived = Real(_request[@"parameters"][@"arenaInfo"][@"derivedDataPath"] ?: @"/");
  NSDictionary *workspace = Object(cache, @"workspace", _messages[@"workspace"]);
  NSMutableDictionary<NSString *, NSString *> *contents = [NSMutableDictionary dictionary], *settings = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, NSArray *> *listings = [NSMutableDictionary dictionary];
  NSMutableDictionary<NSString *, NSArray *> *manifests = [NSMutableDictionary dictionary];
  NSMutableSet<NSString *> *headers = [NSMutableSet set], *mine = [NSMutableSet set];
  NSString *opened = _request[@"containerPath"] ?: @"/";
  // A package's manifest and sources are in `projects` too, Xcode's own files in .swiftpm.
  NSMutableArray<NSString *> *containers = [NSMutableArray arrayWithObject:Real([opened isEqualToString:self.root] ? [opened stringByAppendingPathComponent:@".swiftpm"] : opened)];
  if (!workspace) {
    return nil;
  }
  for (NSString *file in self.settingsFiles) {
    contents[file] = Digest(file);
  }
  for (NSString *signature in workspace[@"projects"]) {
    NSDictionary *project = Object(cache, @"project", signature);
    NSString *root = Real(project[@"projectDirectory"] ?: @"/");
    if (!project) {
      return nil;
    }
    if ([root hasPrefix:[derived stringByAppendingString:@"/"]]) {   // packages that Xcode has checked out
      continue;
    }
    NSMutableSet<NSString *> *files = [NSMutableSet set], *folders = [NSMutableSet setWithObject:root];
    CollectFiles(project[@"groupTree"], root, root, files);
    for (NSString *file in files) {
      NSString *folder = file.stringByDeletingLastPathComponent;
      while (![folders containsObject:folder]) {
        [folders addObject:folder];
        if (![folder hasPrefix:[root stringByAppendingString:@"/"]]) {
          break;
        }
        folder = folder.stringByDeletingLastPathComponent;
      }
      if ([file.pathExtension isEqualToString:@"h"]) {
        [headers addObject:file];
      }
    }
    NSSet<NSString *> *known = [files setByAddingObjectsFromSet:folders];
    BOOL wholeRoot = NO;   // a package's target with `path: "."`
    for (NSDictionary *target in project[@"groupTree"][@"children"]) {
      wholeRoot = wholeRoot || ([target[@"path"] isAbsolutePath] && [Real(target[@"path"]) isEqualToString:root]);
    }
    for (NSString *folder in folders) {
      List(folder, known, wholeRoot || ![folder isEqualToString:root], derived, listings);
    }
    [mine unionSet:known];
    NSMutableSet<NSString *> *seen = [known mutableCopy];
    for (NSString *folder in folders) {
      [seen addObjectsFromArray:[folder stringsByAppendingPaths:Names(folder) ?: @[]]];
    }
    for (NSString *file in [seen.allObjects pathsMatchingExtensions:@[ @"xcconfig" ]]) {
      AddSettings(file, settings);
    }
    // Notes and logs come and go in the root, so it counts only if there are sources in it.
    NSPredicate *source = [NSPredicate predicateWithFormat:@"stringByDeletingLastPathComponent == %@ AND pathExtension == 'swift' AND NOT lastPathComponent BEGINSWITH 'Package'", root];
    if (!wholeRoot && ![files filteredSetUsingPredicate:source].count) {
      listings[root] = nil;
    }
    manifests[root] = Manifests(root);
    for (NSString *file in [root stringsByAppendingPaths:manifests[root]]) {
      contents[file] = Digest(file);
    }
    if ([[project[@"path"] pathExtension] isEqualToString:@"xcodeproj"]) {
      [containers addObject:Real(project[@"path"])];
    }
  }
  for (NSString *container in containers) {
    listings[container] = Names(container);
    for (NSString *name in [NSFileManager.defaultManager enumeratorAtPath:container]) {
      NSString *file = [container stringByAppendingPathComponent:name];
      BOOL folder = NO, scheme = [name hasSuffix:@"xcschemes"] || [name hasSuffix:@".xcscheme"];
      if (![NSFileManager.defaultManager fileExistsAtPath:file isDirectory:&folder] || ([name containsString:@"xcuserdata"] && !scheme)) {
        continue;
      }
      if (folder) {
        listings[file] = Names(file);
      } else {
        contents[file] = Digest(file);
      }
      if ([name hasSuffix:@".xcscheme"]) {
        NSXMLDocument *document = [[NSXMLDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:file] options:0 error:nil];
        for (NSXMLNode *reference in [document nodesForXPath:@"//TestPlanReference/@reference" error:nil]) {   // container:Some.xctestplan
          NSString *plan = [container.stringByDeletingLastPathComponent stringByAppendingPathComponent:[reference.stringValue componentsSeparatedByString:@":"].lastObject];
          contents[plan] = Digest(plan);
        }
      }
    }
  }
  return @{ @"contents" : contents, @"listings" : listings, @"manifests" : manifests, @"headers" : headers, @"known" : mine, @"settings" : settings };
}

- (NSString *)changedInProject:(BOOL)allowingNewSwift {
  NSDictionary<NSString *, NSArray *> *listings = _state[@"project"][@"listings"];
  NSDictionary<NSString *, NSString *> *contents = _state[@"project"][@"contents"];
  for (NSString *file in contents) {
    if (![contents[file] isEqual:Digest(file)]) {
      return [file.lastPathComponent stringByAppendingString:@" changed"];
    }
  }
  NSDictionary<NSString *, NSArray *> *manifests = _state[@"project"][@"manifests"];
  for (NSString *root in manifests) {
    if (![Manifests(root) isEqual:manifests[root]]) {
      return [root.lastPathComponent stringByAppendingString:@" has other manifests"];
    }
  }
  for (NSString *directory in listings) {
    NSSet<NSString *> *before = [NSSet setWithArray:listings[directory]], *now = [NSSet setWithArray:Names(directory)];
    for (NSString *name in [before setByAddingObjectsFromSet:now]) {
      BOOL new = ![before containsObject:name], swift = [name.pathExtension isEqualToString:@"swift"];
      if ((new || ![now containsObject:name]) && !(new && swift && allowingNewSwift)) {
        return [NSString stringWithFormat:@"%@ is %@", name, new ? @"new" : @"gone"];
      }
    }
  }
  return nil;
}

- (NSString *)outdated {
  if (!_messages) {
    return access([self file:@"failed"].fileSystemRepresentation, F_OK) ? @"it hasn't been built with skyroom yet" : @"the last build failed";
  }
  if ([_state[@"unrepeatable"] length]) {
    return _state[@"unrepeatable"];
  }
  if (![_state[@"service"] isEqual:SRServicePath()] || ![_state[@"serviceModified"] isEqual:SRModified(SRServicePath())]) {
    return @"another Xcode is selected";
  }
  if (access(self.database.fileSystemRepresentation, F_OK)) {
    return @"the build folder is new";
  }
  for (NSString *file in _state[@"testRuns"]) {
    if (access(file.fileSystemRepresentation, F_OK)) {
      return [file.lastPathComponent stringByAppendingString:@" is gone from the build folder"];
    }
  }
  NSDictionary<NSString *, NSString *> *then = _state[@"environment"], *now = Variables();
  for (NSString *name in self.scripts.count ? [[NSSet setWithArray:now.allKeys] setByAddingObjectsFromArray:then.allKeys] : nil) {
    if (![now[name] isEqual:then[name]]) {
      return [NSString stringWithFormat:@"the variable %@ has another value", name];
    }
  }
  return [self changedInProject:NO];
}

- (NSString *)changedBesidesSwiftSince:(NSDate *)started {
  NSDate *seen = [_began ?: started earlierDate:started];
  NSDictionary<NSString *, NSDictionary *> *written = self.written;
  NSDictionary<NSString *, NSDate *> *changes = self.changesOfInputs;
  for (NSString *file in changes) {
    NSNumber *changed = written[file][@"changed"];
    NSDate *taken = [written[file][@"made"] boolValue] ? started : seen;   // an app that started after a build has what the build made
    if ([changes[file] compare:seen] == NSOrderedDescending && !(changed && changed.doubleValue <= taken.timeIntervalSince1970)) {
      return [file.lastPathComponent stringByAppendingString:@" changed"];
    }
  }
  return [_state[@"edited"] length] ? _state[@"edited"] : [self changedInProject:YES];
}

- (BOOL)lacks:(NSString *)source {
  NSArray<NSString *> *names = _state[@"project"][@"listings"][Real(source.stringByDeletingLastPathComponent)];
  return names && ![names containsObject:source.lastPathComponent];
}

- (NSString *)touchedAgain {
  return [[_state[@"touched"] firstObject] lastPathComponent];
}

// The project's files that aren't Swift, and what its scripts make, from the description the service has just built from.
- (NSDictionary<NSString *, NSArray<NSString *> *> *)filesIn:(NSDictionary *)project derived:(NSString *)derived {
  NSString *folder = _session[@"cachePath"];
  NSString *used = [NSString stringWithContentsOfFile:[folder stringByAppendingPathComponent:@"prior-build-descriptions.txt"] encoding:NSUTF8StringEncoding error:nil];
  used = [[used stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsSeparatedByString:@"\n"].lastObject;
  NSData *data = [NSData dataWithContentsOfFile:[folder stringByAppendingFormat:@"/%@.xcbuilddata/manifest.json", used]];
  NSDictionary<NSString *, NSDictionary *> *commands = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil][@"commands"] : nil;
  NSMutableSet<NSString *> *inputs = [NSMutableSet set], *made = [NSMutableSet set];
  for (NSDictionary *command in commands.allValues) {
    if ([command[@"tool"] isEqual:@"code-sign-task"] || [command[@"tool"] isEqual:@"phony"]) {
      continue;
    }
    for (NSString *input in command[@"inputs"]) {
      if (input.absolutePath && ![input.stringByStandardizingPath.pathExtension isEqualToString:@"swift"]) {
        [inputs addObject:input.stringByStandardizingPath];
      }
    }
    for (NSString *output in [command[@"tool"] isEqual:@"shell"] ? command[@"outputs"] : nil) {
      [made addObject:Real(output)];
    }
  }
  NSMutableSet<NSString *> *mine = [NSMutableSet setWithSet:project[@"headers"]];
  for (NSString *input in inputs) {
    NSString *path = Real(input);
    if ([project[@"known"] containsObject:path.stringByDeletingLastPathComponent] && ![path hasPrefix:[derived stringByAppendingString:@"/"]]) {
      [mine addObject:path];
    }
  }
  return @{ @"inputs" : mine.allObjects, @"made" : made.allObjects };
}

- (NSString *)unrepeatableIn:(NSDictionary *)project {
  NSString *derived = _request[@"parameters"][@"arenaInfo"][@"derivedDataPath"];
  for (NSString *plugins in @[ @"SourcePackages/plugins", @"Build/Intermediates.noindex/BuildToolPluginIntermediates" ]) {
    if ([NSFileManager.defaultManager contentsOfDirectoryAtPath:[derived stringByAppendingPathComponent:plugins] error:nil].count) {
      return @"a package has a plugin that runs in xcodebuild";
    }
  }
  for (NSString *file in project[@"contents"]) {
    if ([file.lastPathComponent hasPrefix:@"Package"] && [file.pathExtension isEqualToString:@"swift"] &&
        [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] containsString:@"gitInformation"]) {
      return [file.lastPathComponent stringByAppendingString:@" asks for the state of git"];
    }
  }
  for (NSString *file in self.settingsFiles) {
    if ([[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] containsString:@"#include"]) {
      return [file.lastPathComponent stringByAppendingString:@" includes other files"];
    }
  }
  NSDictionary<NSString *, NSXMLDocument *> *schemes = [self schemesIn:project];
  NSString *scheme = schemes.allKeys.firstObject, *problem = nil;
  if (schemes.count > 1) {
    return [NSString stringWithFormat:@"there is more than one %@", scheme.lastPathComponent];
  }
  NSString *log = [NSString stringWithContentsOfFile:[self file:@"xcodebuild.log"] encoding:NSUTF8StringEncoding error:nil];
  [SRSchemeScripts(schemes[scheme], log ?: @"", &problem) writeToFile:[self file:@"scripts.plist"] atomically:YES];
  return problem;
}

- (void)finishSince:(NSDate *)started before:(NSDictionary *)before {
  [self readMessages];
  NSDictionary *project = _messages ? self.project : nil;
  if (!project) {
    [self forget];
    return;
  }
  NSString *derived = Real(_request[@"parameters"][@"arenaInfo"][@"derivedDataPath"] ?: @"/"), *unrepeatable = [self unrepeatableIn:project], *edited = nil;
  NSMutableArray<NSString *> *touched = [NSMutableArray array];
  if ([[self.scripts valueForKey:@"settings"] containsObject:@YES]) {   // the service reads them again, for a script they were recorded
    [project[@"contents"] addEntriesFromDictionary:project[@"settings"]];
  }
  for (NSString *path in [[project[@"contents"] allKeys] arrayByAddingObjectsFromArray:[project[@"listings"] allKeys]]) {
    // The build itself makes folders in the project file or .swiftpm, and maybe its own in the project's.
    BOOL itself = [derived hasPrefix:[path stringByAppendingString:@"/"]] || (project[@"listings"][path] && ([path containsString:@".xcodeproj"] || [path containsString:@"/.swiftpm"]));
    NSDate *changed = Changed(path);   // nil for a test plan that a scheme names in vain
    NSString *what = project[@"contents"][path] ? @"contents" : @"listings";
    if (!itself && changed && [changed compare:started] != NSOrderedAscending && ![before[what][path] ?: before[@"settings"][path] isEqual:project[what][path]]) {
      [touched addObject:path];
      edited = [_touchedBefore containsObject:path] ? edited : path;
    }
  }
  NSString *products = _request[@"parameters"][@"arenaInfo"][@"buildProductsPath"] ?: @"";
  NSArray<NSString *> *testRuns = [Names(products) pathsMatchingExtensions:@[ @"xctestrun" ]];   // written by xcodebuild itself
  NSDictionary *seen = @{ @"contents" : project[@"contents"], @"listings" : project[@"listings"], @"manifests" : project[@"manifests"] };
  NSDictionary<NSString *, NSArray<NSString *> *> *files = [self filesIn:project derived:derived];
  _state = @{ @"project" : seen, @"inputs" : files[@"inputs"], @"made" : files[@"made"], @"service" : SRServicePath(), @"serviceModified" : SRModified(SRServicePath()),
              @"products" : products, @"testRuns" : [products stringsByAppendingPaths:testRuns ?: @[]],
              @"environment" : self.scripts.count ? Variables() : @{}, @"unrepeatable" : unrepeatable ?: During(edited ?: touched.firstObject) ?: @"",
              @"touched" : touched, @"edited" : During(edited) ?: @"" };
  [_state writeToFile:[self file:@"state.plist"] atomically:YES];
  [self.folders writeToFile:[self file:@"folders.plist"] atomically:YES];
}
@end
