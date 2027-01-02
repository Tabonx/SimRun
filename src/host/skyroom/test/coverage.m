#import "coverage.h"
#import "../reload/reload.h"

static NSString *Text(NSData *data) {   // lines that aren't UTF-8 are read as ISO Latin-1, which any byte is
  NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
  if (text) {
    return text;
  }
  NSMutableArray *lines = [NSMutableArray array];
  for (NSString *line in [[[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding] componentsSeparatedByString:@"\n"]) {
    [lines addObject:[[NSString alloc] initWithData:[line dataUsingEncoding:NSISOLatin1StringEncoding] encoding:NSUTF8StringEncoding] ?: line];
  }
  return [lines componentsJoinedByString:@"\n"];
}

static NSString *Output(NSArray<NSString *> *command, NSString **errors) {
  NSData *output = nil;
  NSString *said = nil;
  if (SRTool(command, &output, &said)) {
    *errors = [said stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    return nil;
  }
  return Text(output);
}

NSArray<NSString *> *CoveredBinaries(NSArray<TestTarget *> *targets) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *xcode = TestTarget.developerDirectory.stringByDeletingLastPathComponent;
  NSData *mark = [@"__llvm_covmap" dataUsingEncoding:NSUTF8StringEncoding];
  NSMutableOrderedSet<NSString *> *products = [NSMutableOrderedSet orderedSet], *binaries = [NSMutableOrderedSet orderedSet];
  for (TestTarget *t in targets) {
    [products addObjectsFromArray:[@[ t.bundle, t.host, t.app ?: t.host ] arrayByAddingObjectsFromArray:t.products ?: @[]]];
    for (NSString *folder in [t.environment[@"DYLD_FRAMEWORK_PATH"] componentsSeparatedByString:@":"]) {
      NSArray *frameworks = [folder hasPrefix:xcode] ? nil : [[fm contentsOfDirectoryAtPath:folder error:nil] pathsMatchingExtensions:@[ @"framework" ]];
      [products addObjectsFromArray:[folder stringsByAppendingPaths:frameworks ?: @[]]];
    }
  }
  for (NSString *product in products) {
    for (NSString *name in [fm enumeratorAtPath:product]) {
      NSString *path = [product stringByAppendingPathComponent:name].stringByResolvingSymlinksInPath;
      NSData *file = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedAlways error:nil];
      if (![path containsString:@".dSYM/"] && [file rangeOfData:mark options:0 range:NSMakeRange(0, file.length)].length) {
        [binaries addObject:path];
      }
    }
  }
  return binaries.array;
}

NSDictionary<NSString *, NSIndexSet *> *ChangedLines(NSString *since, NSString **error) {
  NSArray *sources = @[ @"--", @":/*.swift", @":/*.m", @":/*.mm", @":/*.c", @":/*.cc", @":/*.cpp", @":/*.h", @":/*.hpp" ];
  NSArray *diff = @[ @"/usr/bin/git", @"-c", @"core.quotePath=false", @"diff", @"-U0", @"--no-color", @"--no-ext-diff", @"--no-prefix", @"--no-relative", @"--inter-hunk-context=0",
                     @"--output-indicator-new=>", @"--merge-base", since ?: @"HEAD" ];
  NSArray *untracked = @[ @"/usr/bin/git", @"-c", @"core.quotePath=false", @"ls-files", @"--others", @"--exclude-standard", @"--full-name" ];
  NSString *root = Output(@[ @"/usr/bin/git", @"rev-parse", @"--show-toplevel" ], error);
  root = [root stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
  NSString *edited = root ? Output([diff arrayByAddingObjectsFromArray:sources], error) : nil;
  NSString *added = edited ? Output([untracked arrayByAddingObjectsFromArray:sources], error) : nil;
  if (!added) {
    return nil;
  }
  NSMutableDictionary<NSString *, NSMutableIndexSet *> *changed = [NSMutableDictionary dictionary];
  NSMutableIndexSet *lines = nil;
  for (NSString *line in [edited componentsSeparatedByString:@"\n"]) {
    if ([line hasPrefix:@"+++ "]) {
      NSString *name = [[line substringFromIndex:4] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\t"]];
      changed[[root stringByAppendingPathComponent:name].stringByResolvingSymlinksInPath] = lines = [NSMutableIndexSet indexSet];
    } else if ([line hasPrefix:@"@@ "]) {
      NSArray<NSString *> *hunk = [[line componentsSeparatedByString:@" "][2] componentsSeparatedByString:@","];
      [lines addIndexesInRange:NSMakeRange(hunk[0].integerValue, hunk.count > 1 ? hunk[1].integerValue : 1)];
    }
  }
  for (NSString *name in [added componentsSeparatedByString:@"\n"]) {
    if (name.length) {   // not in git yet: all of its lines
      changed[[root stringByAppendingPathComponent:name].stringByResolvingSymlinksInPath] = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(1, INT_MAX)];
    }
  }
  return changed;
}

// How often each line ran, by file
static NSDictionary<NSString *, NSDictionary<NSNumber *, NSNumber *> *> *Counts(NSArray<NSString *> *binaries, NSString *folder, NSString **error) {
  NSString *profile = [folder stringByAppendingPathComponent:@"all.profdata"];
  NSArray *raw = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil] pathsMatchingExtensions:@[ @"profraw" ]];
  if (!raw.count) {
    *error = @"nothing of this build ran";
    return nil;
  }
  NSArray *merge = @[ @"/usr/bin/xcrun", @"llvm-profdata", @"merge", @"-sparse", @"-failure-mode=all", @"-o", profile ];
  NSMutableArray *export = [@[ @"/usr/bin/xcrun", @"llvm-cov", @"export", @"-format=lcov", @"-skip-functions", @"-instr-profile", profile ] mutableCopy];
  for (NSString *binary in binaries) {
    [export addObjectsFromArray:@[ @"-arch=arm64", @"-object", binary ]];
  }
  NSString *lcov = Output([merge arrayByAddingObjectsFromArray:[folder stringsByAppendingPaths:raw]], error) ? Output(export, error) : nil;
  NSMutableDictionary *counts = lcov ? [NSMutableDictionary dictionary] : nil;
  NSMutableDictionary<NSNumber *, NSNumber *> *file = nil;
  for (NSString *line in [lcov componentsSeparatedByString:@"\n"]) {
    if ([line hasPrefix:@"SF:"]) {
      counts[[line substringFromIndex:3].stringByResolvingSymlinksInPath] = file = [NSMutableDictionary dictionary];
    } else if ([line hasPrefix:@"DA:"]) {
      NSArray<NSString *> *pair = [[line substringFromIndex:3] componentsSeparatedByString:@","];
      file[@(pair[0].integerValue)] = @(pair[1].longLongValue);
    }
  }
  return counts;
}

static BOOL Matches(NSString *text, NSString *pattern) {
  return [text rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound;
}

NSDictionary *Coverage(NSArray<NSString *> *binaries, NSString *folder, NSDictionary<NSString *, NSIndexSet *> *changed, NSString **error) {
  NSDictionary<NSString *, NSDictionary<NSNumber *, NSNumber *> *> *counts = Counts(binaries, folder, error);
  if (!counts) {
    return nil;
  }
  NSDate *built = NSDate.distantPast;
  for (NSString *binary in binaries) {
    NSUInteger products = [binary rangeOfString:@"/Products/" options:NSBackwardsSearch].location;
    NSString *beside = products == NSNotFound ? @"" : [binary substringToIndex:products];
    NSDate *build = SRModified([beside stringByAppendingString:@"/Intermediates.noindex/XCBuildData/build.db"]);   // of a build that left the binary as it was too
    built = [[built laterDate:SRModified(binary)] laterDate:build ?: built];
  }
  NSString *here = [NSFileManager.defaultManager.currentDirectoryPath.stringByResolvingSymlinksInPath stringByAppendingString:@"/"];
  NSMutableArray *files = [NSMutableArray array], *ranges = [NSMutableArray array], *notes = [NSMutableArray array];
  for (NSString *path in [(changed ? changed.allKeys : counts.allKeys) sortedArrayUsingSelector:@selector(compare:)]) {
    NSString *name = [path hasPrefix:here] ? [path substringFromIndex:here.length] : path;
    NSData *source = [NSData dataWithContentsOfFile:path];
    if (!source || (!changed && name == path) || Matches(path, @"/(SourcePackages|Intermediates\\.noindex)/")) {
      continue;
    }
    if (!counts[path] && [path.pathExtension hasPrefix:@"h"]) {   // most have only declarations
      continue;
    }
    if (!counts[path]) {
      [notes addObject:[name stringByAppendingString:@" isn't in this build, or has no code"]];
      continue;
    }
    NSString *text = Text(source);
    if (Matches(text, @"(?m)^[ \\t]*[#@]?(\\w+ )*import <?(XCTest|Testing)\\b")) {
      continue;
    }
    if ([SRModified(path) compare:built] == NSOrderedDescending) {
      [notes addObject:[name stringByAppendingString:@" changed after the build, so its lines may be wrong: build again"]];
    }
    NSUInteger lines = 0, run = 0, number = 0;
    NSMutableDictionary *range = nil;
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
      number++;
      NSNumber *count = !changed || [changed[path] containsIndex:number] ? counts[path][@(number)] : nil;
      if (count && !Matches(line, @"^(?!\\s*(//|/\\*|\\*(\\s|/|$))).*\\w")) {   // a brace or a comment belongs to what is around it
        continue;
      }
      lines += count != nil;
      run += count.longLongValue > 0;
      if (!count || count.longLongValue) {
        range = nil;
        continue;
      }
      if (!range) {
        range = [@{ @"file": name, @"from": @(number), @"code": [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] } mutableCopy];
        [ranges addObject:range];
      }
      range[@"to"] = @(number);
    }
    [files addObject:@{ @"file": name, @"lines": @(lines), @"run": @(run) }];
  }
  return @{ @"lines": [files valueForKeyPath:@"@sum.lines"], @"run": [files valueForKeyPath:@"@sum.run"], changed ? @"ranges" : @"files": changed ? ranges : files, @"notes": notes };
}

void PrintCoverage(NSDictionary *c) {
  NSMutableString *text = [NSMutableString stringWithFormat:@"\nTests ran %@ of the %@ %@lines of code%@", c[@"run"], c[@"lines"],
                                                            c[@"files"] ? @"" : @"changed ", [c[@"ranges"] count] ? @", but not:" : @""];
  for (NSDictionary *r in c[@"ranges"]) {
    NSString *to = [r[@"to"] isEqual:r[@"from"]] ? @"" : [NSString stringWithFormat:@"-%@", r[@"to"]];
    [text appendFormat:@"\n  %@:%@%@  %@", r[@"file"], r[@"from"], to, r[@"code"]];
  }
  for (NSDictionary *f in c[@"files"]) {
    [text appendFormat:@"\n  %@: %@ of %@", f[@"file"], f[@"run"], f[@"lines"]];
  }
  for (NSString *note in c[@"notes"]) {
    [text appendFormat:@"\n  %@", note];
  }
  puts(text.UTF8String);
}
