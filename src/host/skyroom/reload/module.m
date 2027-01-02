// How to compile one file of a module, without a build system. Xcode's build description has the swiftc command of each
// module, whose driver prints the compiler's own command, dependencies resolved, for us to run on the changed files alone.
#import "reload.h"

@implementation SRModule {
  NSSet<NSString *> *_imported;
  NSMutableArray<NSString *> *_sources;
  NSArray<NSString *> *_compile, *_emit;   // the compiler's commands, without their input and output files
  NSString *_map;                          // the explicit module map: where every module it imports is
  NSString *_dependencies;                 // without a map: the build's list of the files it read
}

// The arguments of the newest build's swiftc command whose object files go to `directory`. The description is msgpack; the
// command is an array of strings in it.
static NSArray<NSString *> *BuildArguments(NSString *directory, NSString **description) {
  NSRange intermediates = [directory rangeOfString:@"/Intermediates.noindex/"];
  if (intermediates.location == NSNotFound) {
    return nil;
  }
  NSString *folder = [[directory substringToIndex:NSMaxRange(intermediates)] stringByAppendingString:@"XCBuildData"];
  NSMutableArray<NSString *> *stores = [NSMutableArray array];
  for (NSString *entry in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
    NSString *store = [folder stringByAppendingFormat:@"/%@/task-store.msgpack", entry];
    if ([entry.pathExtension isEqualToString:@"xcbuilddata"] && SRModified(store)) {
      [stores addObject:store];
    }
  }
  [stores sortUsingComparator:^(NSString *a, NSString *b) {
    return [SRModified(b) compare:SRModified(a)];
  }];
  static const char kBuilder[] = "builtin-SwiftDriver";
  NSString *map = [directory stringByAppendingString:@"/"];
  for (NSString *store in stores) {
    NSData *data = [NSData dataWithContentsOfFile:store options:NSDataReadingMappedAlways error:nil];
    const uint8_t *start = data.bytes, *end = start + data.length, *found = start;
    while ((found = memmem(found, end - found, kBuilder, sizeof kBuilder - 1))) {
      const uint8_t *p = found - 1;   // its own header: a string of up to 31 bytes has one of one byte
      found += sizeof kBuilder - 1;
      NSMutableArray<NSString *> *strings = [NSMutableArray array];
      while (p < end) {
        size_t n;
        if ((*p & 0xe0) == 0xa0) {
          n = *p++ & 0x1f;
        } else if (*p == 0xd9 && p + 2 < end) {
          n = p[1];
          p += 2;
        } else if (*p == 0xda && p + 3 < end) {
          n = p[1] << 8 | p[2];
          p += 3;
        } else {
          break;
        }
        NSString *string = p + n <= end ? [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] : nil;
        if (!string) {
          break;
        }
        [strings addObject:string];
        p += n;
      }
      NSUInteger output = [strings indexOfObject:@"-output-file-map"], driver = [strings indexOfObject:@"--"];
      if (output != NSNotFound && output + 1 < strings.count && [strings[output + 1] hasPrefix:map] && driver != NSNotFound) {
        *description = store;
        return [strings subarrayWithRange:NSMakeRange(driver + 1, strings.count - driver - 1)];
      }
    }
  }
  return nil;
}

// What a shell makes of a command line.
static NSArray<NSString *> *Words(NSString *line) {
  NSMutableArray<NSString *> *words = [NSMutableArray array];
  NSMutableData *word = nil;
  char quote = 0;
  for (const char *p = line.UTF8String; *p; p++) {
    if (!quote && (*p == ' ' || *p == '\n' || *p == '\t')) {
      if (word) {
        [words addObject:[[NSString alloc] initWithData:word encoding:NSUTF8StringEncoding]];
        word = nil;
      }
      continue;
    }
    word = word ?: [NSMutableData data];
    if (*p == quote) {
      quote = 0;
    } else if (!quote && (*p == '\'' || *p == '"')) {
      quote = *p;
    } else {
      if (*p == '\\' && quote != '\'' && p[1]) {
        p++;
      }
      [word appendBytes:p length:1];
    }
  }
  if (word) {
    [words addObject:[[NSString alloc] initWithData:word encoding:NSUTF8StringEncoding]];
  }
  return words;
}

static NSArray<NSString *> *Without(NSArray<NSString *> *arguments, NSSet<NSString *> *flags, NSSet<NSString *> *options) {
  NSMutableArray<NSString *> *kept = [NSMutableArray array];
  for (NSUInteger i = 0; i < arguments.count; i++) {
    if ([options containsObject:arguments[i]]) {
      i++;
    } else if (![flags containsObject:arguments[i]]) {
      [kept addObject:arguments[i]];
    }
  }
  return kept;
}

// With what its lists of files (@list) have in their place.
static NSArray<NSString *> *Expanded(NSArray<NSString *> *arguments) {
  NSMutableArray<NSString *> *all = [NSMutableArray array];
  for (NSString *argument in arguments) {
    NSString *list = [argument hasPrefix:@"@"] ? [NSString stringWithContentsOfFile:[argument substringFromIndex:1] encoding:NSUTF8StringEncoding error:nil] : nil;
    [all addObjectsFromArray:list ? Words(list) : @[ argument ]];
  }
  return all;
}

static BOOL IsSwift(NSString *argument) {
  return [argument.pathExtension isEqualToString:@"swift"];
}

- (NSString *)takeCommands:(NSArray<NSString *> *)arguments into:(NSString *)directory {
  _sources = [NSMutableArray array];
  for (NSString *argument in arguments = Expanded(arguments)) {
    if (IsSwift(argument)) {
      [self addSource:argument.absolutePath ? argument : AbsolutePath(argument)];
    }
  }
  arguments = [arguments filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *argument, id bindings) {
    return !IsSwift(argument) || !access(argument.fileSystemRepresentation, F_OK);   // the driver gives up when one is gone
  }]];
  NSMutableArray<NSString *> *command =
      [Without(arguments, [NSSet setWithObjects:@"-incremental", @"-use-frontend-parseable-output", @"-parseable-output", @"-v", @"-cache-compile-job", nil],
               [NSSet setWithObjects:@"-index-store-path", @"-index-unit-output-path", @"-cas-path", @"-cas-plugin-path", @"-cas-plugin-option",
                                     @"-scanner-prefix-map", @"-scanner-prefix-map-sdk", @"-scanner-prefix-map-toolchain", nil]) mutableCopy];
  if ([arguments containsObject:@"-cache-compile-job"]) {   // its modules are only in the cache
    [command removeObject:@"-explicit-module-build"];
  }
  if (![command containsObject:@"-explicit-module-build"]) {   // a precompiled bridging header is there too, or was a temporary file
    [command addObject:@"-disable-bridging-pch"];
  }
  [command addObjectsFromArray:@[ @"-driver-print-jobs", @"-driver-batch-count", @"1" ]];
  if (![command containsObject:@"-enable-batch-mode"] && ![command containsObject:@"-whole-module-optimization"] && ![command containsObject:@"-wmo"]) {
    [command addObject:@"-enable-batch-mode"];
  }
  NSData *printed;
  NSString *errors;
  if (SRTool(command, &printed, &errors)) {
    return errors.length ? errors : @"the Swift driver failed";
  }
  NSSet *flags = [NSSet setWithObjects:@"-primary-file", @"-emit-reference-dependencies", @"-index-system-modules", @"-index-ignore-clang-modules", nil];
  NSSet *options = [NSSet setWithObjects:@"-o", @"-emit-dependencies-path", @"-emit-const-values-path", @"-emit-reference-dependencies-path",
                                         @"-serialize-diagnostics-path", @"-index-unit-output-path", @"-index-store-path", @"-const-gather-protocols-file",
                                         @"-supplementary-output-file-map", @"-filelist", @"-primary-filelist", @"-output-filelist",
                                         @"-index-unit-output-path-filelist", @"-emit-module-doc-path", @"-emit-module-source-info-path",
                                         @"-emit-objc-header-path", @"-emit-tbd-path", @"-emit-abi-descriptor-path", @"-num-threads", nil];
  for (NSString *line in [[[NSString alloc] initWithData:printed encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"]) {
    NSArray<NSString *> *job = Words(line);
    BOOL compiles = [job containsObject:@"-c"], emits = !compiles && [job containsObject:@"-emit-module"];
    if (![job containsObject:@"-frontend"] || (!compiles && !emits) || (compiles && _compile)) {
      continue;
    }
    NSMutableArray<NSString *> *rest = [NSMutableArray array];
    for (NSString *argument in Without(job, flags, options)) {
      if (!IsSwift(argument)) {
        [rest addObject:argument];
      }
    }
    if (compiles) {
      _compile = rest;
    } else {
      _emit = rest;
      NSUInteger dependencies = [job indexOfObject:@"-emit-dependencies-path"];
      _dependencies = dependencies == NSNotFound ? nil : job[dependencies + 1];
    }
  }
  if (!_compile || !self.sources.count) {
    return @"the Swift driver printed no command that compiles a file";
  }
  NSUInteger name = [_compile indexOfObject:@"-module-name"], map = [_compile indexOfObject:@"-explicit-swift-module-map-file"];
  _name = name == NSNotFound ? @"main" : _compile[name + 1];
  if (map != NSNotFound) {
    NSString *copy = [directory stringByAppendingPathComponent:@"modules.json"];
    [NSFileManager.defaultManager removeItemAtPath:copy error:nil];
    if (![NSFileManager.defaultManager copyItemAtPath:_compile[map + 1] toPath:copy error:nil]) {
      return @"the Swift driver left no list of modules";
    }
    [self useMap:copy];
  }
  return nil;
}

- (void)useMap:(NSString *)map {
  _map = map;
  NSArray<NSString *> * (^replaced)(NSArray<NSString *> *) = ^(NSArray<NSString *> *arguments) {
    NSMutableArray *result = [arguments mutableCopy];
    NSUInteger i = [arguments indexOfObject:@"-explicit-swift-module-map-file"];
    if (i != NSNotFound) {
      result[i + 1] = map;
    }
    return result;
  };
  _compile = replaced(_compile);
  _emit = replaced(_emit);
}

+ (instancetype)moduleWithObjects:(NSString *)directory error:(NSString **)error {
  NSString *cache = SRCacheDirectory(directory), *file = [cache stringByAppendingPathComponent:@"command.json"], *description = nil;
  NSArray<NSString *> *arguments = BuildArguments(directory, &description);
  if (!arguments) {
    *error = [NSString stringWithFormat:@"no Xcode build of %@ is left to take the compiler's flags from: build the app again, or pass --command", directory];
    return nil;
  }
  NSMutableArray *key = [arguments mutableCopy];
  for (NSString *argument in arguments) {   // the list of files, and what the build made last
    if ([argument hasPrefix:@"@"]) {
      [key addObject:[SRModified([argument substringFromIndex:1]) description] ?: @""];
    }
  }
  [key addObject:[SRModified(description) description]];
  [key addObject:[SRModified(NSBundle.mainBundle.executablePath) description] ?: @""];   // another skyroom can make other commands
  SRModule *module = [[SRModule alloc] init];
  NSDictionary *cached = [NSDictionary dictionaryWithContentsOfFile:file];
  if ([cached[@"key"] isEqual:key]) {
    module->_compile = cached[@"compile"];
    module->_emit = cached[@"emit"];
    module->_sources = [cached[@"sources"] mutableCopy];
    module->_map = cached[@"map"];
    module->_dependencies = cached[@"dependencies"];
    module->_name = cached[@"name"];
    return module;
  }
  *error = [module takeCommands:arguments into:cache];
  if (*error) {
    return nil;
  }
  NSMutableDictionary *entry = [@{ @"key" : key, @"compile" : module->_compile, @"emit" : module->_emit ?: @[], @"sources" : module->_sources, @"name" : module->_name } mutableCopy];
  entry[@"map"] = module->_map;
  entry[@"dependencies"] = module->_dependencies;
  [entry writeToFile:file atomically:YES];
  return module;
}

+ (instancetype)moduleWithCommand:(NSString *)command error:(NSString **)error {
  NSMutableArray<NSString *> *arguments = [Words(command) mutableCopy];
  if (![arguments.firstObject hasPrefix:@"/"]) {   // `xcrun -sdk … swiftc`, or a tool in PATH
    [arguments insertObject:@"/usr/bin/env" atIndex:0];
  }
  SRModule *module = [[SRModule alloc] init];
  *error = [module takeCommands:arguments into:SRCacheDirectory(command)];
  return *error ? nil : module;
}

- (NSArray<NSString *> *)sources {
  return [_sources filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *source, id bindings) {
    return !access(source.fileSystemRepresentation, F_OK);
  }]];
}

- (void)addSource:(NSString *)source {
  if (![_sources containsObject:source]) {
    [_sources addObject:source];
  }
}

- (BOOL)compile:(NSDictionary<NSString *, NSString *> *)objects errors:(NSString **)errors {
  NSArray<NSString *> *sources = self.sources;
  NSArray<NSString *> *changed = [sources filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *source, id bindings) {
    return objects[source] != nil;
  }]];
  NSUInteger jobs = MIN((changed.count + 1) / 2, MAX(1, NSProcessInfo.processInfo.activeProcessorCount / 2));
  NSMutableArray<NSString *> *said = [NSMutableArray array];
  __block BOOL failed = NO;
  dispatch_apply(jobs, DISPATCH_APPLY_AUTO, ^(size_t job) {
    NSMutableArray<NSString *> *arguments = [self->_compile mutableCopy], *outputs = [NSMutableArray array];
    for (NSString *source in sources) {
      NSUInteger i = [changed indexOfObject:source];
      if (i != NSNotFound && i % jobs == job) {
        [arguments addObject:@"-primary-file"];
        [outputs addObjectsFromArray:@[ @"-o", objects[source] ]];
      }
      [arguments addObject:self->_inputs[source] ?: source];
    }
    [arguments addObjectsFromArray:outputs];
    NSString *output;
    int status = SRTool(arguments, NULL, &output);
    @synchronized(said) {
      failed = failed || status != 0;
      if (output.length) {
        [said addObject:output];
      }
    }
  });
  *errors = [said componentsJoinedByString:@""];
  return !failed;
}

- (NSMutableArray<NSMutableDictionary *> *)modules {
  NSData *data = _map ? [NSData dataWithContentsOfFile:_map] : nil;
  return data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
}

- (NSSet<NSString *> *)imported {
  if (!_imported) {
    NSMutableSet<NSString *> *names = [NSMutableSet setWithArray:[self.modules valueForKey:@"moduleName"] ?: @[]];
    NSString *files = _map || !_dependencies ? @"" : [NSString stringWithContentsOfFile:_dependencies encoding:NSUTF8StringEncoding error:nil] ?: @"";
    NSRegularExpression *module = [NSRegularExpression regularExpressionWithPattern:@"([^/\\s]+)\\.swiftmodule" options:0 error:nil];
    for (NSTextCheckingResult *match in [module matchesInString:files options:0 range:NSMakeRange(0, files.length)]) {
      [names addObject:[files substringWithRange:[match rangeAtIndex:1]]];
    }
    [names removeObject:_name];
    _imported = names;
  }
  return _imported;
}

- (BOOL)isOlderThan:(NSDate *)date {
  for (NSString *source in self.sources) {
    if (!date || [SRModified(source) compare:date] == NSOrderedDescending) {
      return NO;
    }
  }
  return YES;
}

- (BOOL)emitInterfaceTo:(NSString *)file errors:(NSString **)errors {
  if (!_emit.count) {
    *errors = [NSString stringWithFormat:@"the build has no command that writes the interface of %@", _name];
    return NO;
  }
  NSMutableArray<NSString *> *arguments = [_emit mutableCopy];
  for (NSString *source in self.sources) {
    [arguments addObject:_inputs[source] ?: source];
  }
  [arguments addObjectsFromArray:@[ @"-o", file ]];
  return !SRTool(arguments, NULL, errors);
}

- (void)useInterface:(NSString *)file of:(NSString *)name {
  if (!_map) {   // the compiler looks for modules in the first -I first
    NSArray<NSString *> *search = @[ @"-I", file.stringByDeletingLastPathComponent ];
    if (![_compile containsObject:search[1]]) {
      NSIndexSet *start = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(2, 2)];   // after swift-frontend -frontend
      NSMutableArray<NSString *> *compile = [_compile mutableCopy], *emit = [_emit mutableCopy];
      [compile insertObjects:search atIndexes:start];
      if (emit.count) {
        [emit insertObjects:search atIndexes:start];
      }
      _compile = compile;
      _emit = emit;
    }
    return;
  }
  NSMutableArray<NSMutableDictionary *> *modules = self.modules;
  for (NSMutableDictionary *entry in modules) {
    if ([entry[@"moduleName"] isEqual:name] && entry[@"modulePath"]) {
      entry[@"modulePath"] = file;
    }
  }
  NSString *map = [file.stringByDeletingLastPathComponent stringByAppendingFormat:@"/%@-modules.json", _name];
  [[NSJSONSerialization dataWithJSONObject:modules options:0 error:nil] writeToFile:map atomically:YES];
  [self useMap:map];
}
@end
