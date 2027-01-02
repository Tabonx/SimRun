// command.m — see command.h.
#import "command.h"
#import "client.h"

const Command *gCommand;

// ---------------------------------------------------------------- arguments
const Command *FindCommand(NSArray<NSString *> *words) {
  for (NSUInteger count = MIN(words.count, 2); count; count--) {
    NSString *name = [[words subarrayWithRange:NSMakeRange(0, count)] componentsJoinedByString:@" "];
    for (const Command *const *c = kCommands; *c; c++) {
      if ([(*c)->name isEqualToString:name]) {
        return *c;
      }
    }
  }
  return NULL;
}

const Option *FindOption(const Command *command, NSString *flag) {
  for (; command; command = command->extends) {
    for (const Option *o = command->options; o && o->flags; o++) {
      if ([[o->flags componentsSeparatedByString:@", "] containsObject:flag]) {
        return o;
      }
    }
  }
  return NULL;
}

static NSString *Split(const Command *command, NSArray<NSString *> *args, NSMutableDictionary *options, NSMutableArray<NSString *> *positional, BOOL *help) {
  for (NSUInteger i = 0; i < args.count; i++) {
    NSString *a = args[i];
    NSArray<NSString *> *rest = [args subarrayWithRange:NSMakeRange(i + 1, args.count - i - 1)];
    if ([a isEqualToString:@"--json"]) {   // every command takes it
      gJSON = YES;
      continue;
    }
    if (command->passesAll) {
      [positional addObject:a];
      continue;
    }
    if ([a isEqualToString:@"--"] && !FindOption(command, a)) {
      [positional addObjectsFromArray:rest];
      break;
    }
    if (![a hasPrefix:@"-"] || a.length == 1 || isdigit([a characterAtIndex:1])) {   // -33.86,151.21 is a place
      [positional addObject:a];
      if (command->stopsAtFirst) {
        [positional addObjectsFromArray:rest];
        break;
      }
      continue;
    }
    if ([a isEqualToString:@"-h"] || [a isEqualToString:@"--help"]) {
      *help = YES;
      continue;
    }
    NSString *value = nil;
    NSRange eq = [a rangeOfString:@"="];
    if ([a hasPrefix:@"--"] && eq.location != NSNotFound) {
      value = [a substringFromIndex:NSMaxRange(eq)];
      a = [a substringToIndex:eq.location];
    }
    const Option *option = FindOption(command, a);
    if (!option) {
      return [NSString stringWithFormat:@"unknown option %@", a];
    }
    if (option->kind == kRest) {
      options[option->key] = rest;
      break;
    }
    if (!option->value) {
      if (value) {
        return [NSString stringWithFormat:@"%@ takes no value", a];
      }
      options[option->key] = @YES;
      continue;
    }
    NSMutableArray<NSString *> *values = [NSMutableArray arrayWithObjects:value, nil];
    while (values.count < (option->kind == kPair ? 2 : 1)) {
      if (i + 1 >= args.count) {
        return [NSString stringWithFormat:@"%@ needs %@", a, option->kind == kPair ? option->value : @"a value"];
      }
      [values addObject:args[++i]];
    }
    if (option->kind == kNumber && !(NumberFrom(values[0]) >= 0)) {
      return [NSString stringWithFormat:@"%@ takes a number, not %@", a, values[0]];
    }
    if (option->kind == kRepeated) {
      options[option->key] = options[option->key] ?: [NSMutableArray array];
      [options[option->key] addObject:values[0]];
    } else {
      options[option->key] = option->kind == kPair ? values : values[0];
    }
  }
  return nil;
}

NSString *Parse(const Command *command, NSArray<NSString *> *args, NSMutableDictionary *options, NSMutableArray<NSString *> *positional, BOOL *help) {
  if ([args isEqual:@[ @"--help" ]] || [args isEqual:@[ @"-h" ]]) {
    *help = YES;
    return nil;
  }
  NSString *problem = Split(command, args, options, positional, help);
  gJSON = gJSON || (problem && [args containsObject:@"--json"]);   // it may come after what is wrong
  return problem;
}

// ---------------------------------------------------------------- help
enum { kWidth = 118, kIndent = 8 };

static NSString *Wrapped(NSString *text, NSUInteger indent) {
  NSString *margin = [@"\n" stringByPaddingToLength:indent + 1 withString:@" " startingAtIndex:0];
  NSMutableArray *lines = [NSMutableArray array];
  for (NSString *paragraph in [text componentsSeparatedByString:@"\n"]) {
    if ([paragraph hasPrefix:@" "]) {
      [lines addObject:paragraph];
      continue;
    }
    NSMutableString *line = [NSMutableString string];
    for (NSString *word in [paragraph componentsSeparatedByString:@" "]) {
      if (line.length && indent + line.length + 1 + word.length > kWidth) {
        [lines addObject:line];
        line = [NSMutableString string];
      }
      [line appendFormat:line.length ? @" %@" : @"%@", word];
    }
    [lines addObject:line];
  }
  return [lines componentsJoinedByString:margin];
}

static NSString *Named(const Option *o) {
  return o->value ? [NSString stringWithFormat:@"%@ %@", o->flags, o->value] : o->flags;
}

static NSString *Described(const Command *command) {
  NSString *margin = [@"" stringByPaddingToLength:kIndent withString:@" " startingAtIndex:0];
  NSMutableString *s = [NSMutableString stringWithFormat:@"  %@\n", Wrapped(command->synopsis ? [NSString stringWithFormat:@"%@ %@", command->name, command->synopsis] : command->name, kIndent + 2)];
  [s appendFormat:@"%@%@\n", margin, Wrapped(command->help, kIndent)];
  NSUInteger column = 0;
  for (const Option *o = command->options; o && o->flags; o++) {
    column = MAX(column, Named(o).length + 2);
  }
  for (const Option *o = command->options; o && o->flags; o++) {
    [s appendFormat:@"%@%@%@\n", margin, [Named(o) stringByPaddingToLength:column withString:@" " startingAtIndex:0], Wrapped(o->help, kIndent + column)];
  }
  if (command->extends) {
    [s appendFormat:@"%@and the options of skyroom %@\n", margin, command->extends->name];
  }
  return s;
}

NSString *HelpFor(NSString *name) {
  NSMutableString *s = [NSMutableString string];
  for (const Command *const *c = kCommands; *c; c++) {
    if ([(*c)->name isEqualToString:name] || [(*c)->name hasPrefix:[name stringByAppendingString:@" "]]) {
      [s appendString:Described(*c)];
    }
  }
  return s.length ? s : nil;
}

NSString *HelpForAll(void) {
  NSMutableString *s = [NSMutableString string];
  for (const Command *const *c = kCommands; *c; c++) {
    [s appendString:Described(*c)];
  }
  [s appendString:@"\n"
                  @"Every command takes --json (run: with --detach): one JSON object on stdout, errors included.\n"
                  @"Exit status: 0 done, 1 failed (a script threw, say), 2 wrong arguments, 3 SkyRoom isn't running, 4 no such app,\n"
                  @"5 timed out, 6 the app exited or crashed, 7 it couldn't be started, 8 reload: the change needs a rebuild and a\n"
                  @"relaunch. run without --detach: the app's own.\n"];
  return s;
}

NSString *Overview(void) {
  NSMutableString *s = [NSMutableString stringWithString:@"usage: skyroom <command> [options]\n\n"];
  for (const Command *const *c = kCommands; *c; c++) {
    if ((*c)->does) {
      [s appendFormat:@"  %@%@\n", [[(*c)->name componentsSeparatedByString:@" "][0] stringByPaddingToLength:18 withString:@" " startingAtIndex:0], (*c)->does];
    }
  }
  [s appendString:@"\nskyroom help <command> has its options, skyroom help all everything. The skill (skyroom skill) has examples.\n"];
  return s;
}

int WrongUsage(NSString *name, NSString *problem) {
  problem = problem ?: @"wrong arguments";
  if (gJSON) {
    return FailWith(Error(@"usage", @"%@ (skyroom help %@)", problem, name ?: @"lists them"), nil);
  }
  fprintf(stderr, "%s%s\n", (name ? [NSString stringWithFormat:@"%@, usage:\n%@", problem, HelpFor(name)] : Overview()).UTF8String, HandedOver().UTF8String);
  return kUsage;
}

int Usage(void) {
  return WrongUsage(gCommand ? gCommand->name : nil, nil);
}
