// The scripts that a scheme runs before and after a build. xcodebuild runs them itself, each as `/bin/sh -c` of a file in TMPDIR, and prints
// the whole environment that it gives them.
#import "build.h"
#include <signal.h>
#include <spawn.h>

static pid_t gChild;
volatile sig_atomic_t SRStopped;

static void PassOn(int signal) {
  SRStopped = 1;
  kill(gChild, signal);
}

int SRRunLogged(NSArray<NSString *> *command, NSString *directory, NSDictionary<NSString *, NSString *> *environment, NSString *log) {
  char *argv[command.count + 1];
  for (NSUInteger i = 0; i < command.count; i++) {
    argv[i] = (char *)command[i].UTF8String;
  }
  argv[command.count] = NULL;
  const char **variables = calloc(environment.count + 1, sizeof *variables);
  NSUInteger count = 0;
  for (NSString *name in environment) {
    variables[count++] = [NSString stringWithFormat:@"%@=%@", name, environment[name]].UTF8String;
  }
  posix_spawn_file_actions_t files;
  posix_spawn_file_actions_init(&files);
  posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_addopen(&files, 1, log.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
  posix_spawn_file_actions_adddup2(&files, 1, 2);
  int status = 1;
  if (!posix_spawn_file_actions_addchdir_np(&files, directory.fileSystemRepresentation) && !posix_spawn(&gChild, argv[0], &files, NULL, argv, (char **)variables)) {
    signal(SIGINT, PassOn);
    signal(SIGTERM, PassOn);
    while (waitpid(gChild, &status, 0) < 0 && errno == EINTR) {
    }
    signal(SIGINT, SIG_DFL);
    signal(SIGTERM, SIG_DFL);
  }
  posix_spawn_file_actions_destroy(&files);
  free(variables);
  return status;
}

// ---------------------------------------------------------------- what xcodebuild did
#define BUILD_RESULT @"IDE_BUILD_OPERATION_RESULT"   // only for scripts that run also after a build that failed

// The variables of a script, from `    export NAME=value` lines. A value with other than plain characters is in quotes, with \ before " and \,
// and control characters as \a, \b, \v, \f or \U001b, but for tabs and the ends of lines.
// nil if this isn't how this Xcode prints them.
static NSDictionary<NSString *, NSString *> *Exports(NSScanner *scanner, NSString *file) {
  NSMutableDictionary<NSString *, NSString *> *variables = [NSMutableDictionary dictionary];
  NSString *name, *value, *command = [@"    /bin/sh -c " stringByAppendingFormat:@"%@\n", file];
  if (![scanner scanString:@"    cd " intoString:NULL] || ![scanner scanUpToString:@"\n" intoString:NULL]) {
    return nil;
  }
  [scanner scanString:@"\n" intoString:NULL];
  while ([scanner scanString:@"    export " intoString:NULL]) {
    if (![scanner scanUpToString:@"=" intoString:&name] || ![scanner scanString:@"=" intoString:NULL]) {
      return nil;
    }
    value = @"";
    if ([scanner scanString:@"\"" intoString:NULL]) {
      NSMutableString *text = [NSMutableString string];
      NSRegularExpression *escapes = [NSRegularExpression regularExpressionWithPattern:@"\\\\(?:[\"\\\\abvf]|U[0-9a-fA-F]{4})" options:0 error:nil];
      NSCharacterSet *special = [NSCharacterSet characterSetWithCharactersInString:@"\"\\"];
      for (;;) {
        if ([scanner scanUpToCharactersFromSet:special intoString:&value]) {
          [text appendString:value];
        }
        if ([scanner scanString:@"\"" intoString:NULL]) {
          break;
        }
        NSTextCheckingResult *escape = [escapes firstMatchInString:scanner.string options:NSMatchingAnchored range:NSMakeRange(scanner.scanLocation, scanner.string.length - scanner.scanLocation)];
        if (!escape) {
          return nil;
        }
        NSString *code = [scanner.string substringWithRange:NSMakeRange(escape.range.location + 1, escape.range.length - 1)];
        NSString *control = @{ @"a" : @"\a", @"b" : @"\b", @"v" : @"\v", @"f" : @"\f" }[code];
        [text appendString:control ?: code.length > 1 ? [NSString stringWithFormat:@"%C", (unichar)strtoul([code substringFromIndex:1].UTF8String, NULL, 16)] : code];
        scanner.scanLocation = NSMaxRange(escape.range);
      }
      value = text;
    } else {
      [scanner scanUpToString:@"\n" intoString:&value];
    }
    variables[name] = value;
    if (![scanner scanString:@"\n" intoString:NULL]) {
      return nil;
    }
  }
  return [scanner scanString:command intoString:NULL] ? variables : nil;
}

static NSArray<NSDictionary *> *EnvironmentsIn(NSString *log) {
  NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
  NSRegularExpression *header = [NSRegularExpression regularExpressionWithPattern:@"^SchemeAction .*?(/\\S*/SchemeScriptAction-\\w+\\.sh)\n"
                                                                          options:NSRegularExpressionAnchorsMatchLines
                                                                            error:nil];
  for (NSTextCheckingResult *match in [header matchesInString:log options:0 range:NSMakeRange(0, log.length)]) {
    NSScanner *scanner = [NSScanner scannerWithString:log];
    scanner.charactersToBeSkipped = nil;
    scanner.scanLocation = NSMaxRange(match.range);
    [found addObject:Exports(scanner, [log substringWithRange:[match rangeAtIndex:1]]) ?: @{}];
  }
  return found;
}

// What of a script's environment isn't from that of xcodebuild itself: `set`, and `before` what a list such as PATH began with.
static NSDictionary *Changes(NSDictionary<NSString *, NSString *> *variables, NSDictionary<NSString *, NSString *> *own) {
  NSMutableDictionary<NSString *, NSString *> *set = [NSMutableDictionary dictionary], *before = [NSMutableDictionary dictionary];
  NSMutableArray<NSString *> *unset = [NSMutableArray array];
  for (NSString *name in variables) {
    NSString *value = variables[name], *mine = own[name];
    if ([@[ @"SWBBUILDSERVICE_PATH", @"SWIFT_DETERMINISTIC_HASHING" ] containsObject:name] || [value isEqualToString:mine]) {
      continue;
    }
    if (mine.length && [value hasSuffix:[@":" stringByAppendingString:mine]]) {
      before[name] = [value substringToIndex:value.length - mine.length];
    } else {
      set[name] = value;
    }
  }
  for (NSString *name in own) {
    if (!variables[name]) {
      [unset addObject:name];
    }
  }
  return @{ @"set" : set, @"before" : before, @"unset" : unset };
}

NSArray<NSDictionary *> *SRSchemeScripts(NSXMLDocument *scheme, NSString *log, NSString **problem) {
  NSArray<NSXMLElement *> *first = [scheme nodesForXPath:@"//BuildAction/PreActions/ExecutionAction" error:nil] ?: @[];
  NSArray<NSXMLElement *> *actions = [first arrayByAddingObjectsFromArray:[scheme nodesForXPath:@"//BuildAction/PostActions/ExecutionAction" error:nil] ?: @[]];
  NSArray<NSDictionary *> *environments = EnvironmentsIn(log);
  NSMutableArray<NSDictionary *> *scripts = [NSMutableArray array];
  NSString *always = [[scheme nodesForXPath:@"//BuildAction/@runPostActionsOnFailure" error:nil].firstObject stringValue];
  if ([scheme nodesForXPath:@"//BuildAction/*/ExecutionAction[not(ActionContent/@scriptText)]" error:nil].count) {
    *problem = @"the scheme does more than run scripts before or after a build";
    return nil;
  }
  if (actions.count != environments.count) {
    *problem = @"a script of the scheme hasn't run yet";
    return nil;
  }
  for (NSUInteger i = 0; i < actions.count; i++) {
    NSXMLElement *content = [actions[i] elementsForName:@"ActionContent"].firstObject;
    NSString *title = [content attributeForName:@"title"].stringValue, *text = [content attributeForName:@"scriptText"].stringValue;
    if (![title isEqual:environments[i][@"SCHEME_ACTION_NAME"]]) {
      *problem = @"xcodebuild doesn't tell with what variables it ran a script of the scheme";
      return nil;
    }
    NSMutableDictionary *script = [Changes(environments[i], NSProcessInfo.processInfo.environment) mutableCopy];
    script[@"title"] = title;
    script[@"text"] = [NSString stringWithFormat:@"#!%@\n%@\n", [content attributeForName:@"shellToInvoke"].stringValue ?: @"/bin/sh", text];
    script[@"when"] = i < first.count ? @"before" : [always isEqualToString:@"YES"] ? @"always" : @"after";
    script[@"settings"] = @([content elementsForName:@"EnvironmentBuildable"].count > 0);
    [scripts addObject:script];
  }
  return scripts;
}

// ---------------------------------------------------------------- the same again
int SRRunScript(NSDictionary *script, BOOL failed, NSString *log) {
  NSMutableDictionary<NSString *, NSString *> *environment = [NSProcessInfo.processInfo.environment mutableCopy];
  [environment removeObjectsForKeys:script[@"unset"]];
  [environment addEntriesFromDictionary:script[@"set"]];
  if (script[@"set"][BUILD_RESULT]) {
    environment[BUILD_RESULT] = failed ? @"Failed" : @"Succeeded";
  }
  for (NSString *name in script[@"before"]) {
    environment[name] = [script[@"before"][name] stringByAppendingString:environment[name] ?: @""];
  }
  for (NSString *name in environment.allKeys) {   // é as e and ´, as xcodebuild passes it on
    NSString *value = environment[name];
    environment[name] = nil;
    environment[@(name.fileSystemRepresentation)] = value.length ? @(value.fileSystemRepresentation) : @"";
  }
  char file[PATH_MAX];
  strlcpy(file, [NSTemporaryDirectory() stringByAppendingPathComponent:@"SchemeScriptAction-XXXXXX.sh"].fileSystemRepresentation, sizeof file);
  int fd = mkstemps(file, 3);
  NSData *text = [script[@"text"] dataUsingEncoding:NSUTF8StringEncoding];
  BOOL written = fd >= 0 && write(fd, text.bytes, text.length) == (ssize_t)text.length && !fchmod(fd, 0700);
  close(fd);
  int status = written ? SRRunLogged(@[ @"/bin/sh", @"-c", @(file) ], NSTemporaryDirectory(), environment, log) : 1;
  unlink(file);
  return status;
}
