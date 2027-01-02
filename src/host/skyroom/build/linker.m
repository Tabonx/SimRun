// What the linker says, as diagnostics: it marks no line that names a symbol as an error, and the build service passes on only the names of
// those that are undefined.
#import "build.h"

#define SYMBOLS 5
#define PLACES 3

static NSRegularExpression *Pattern(NSString *pattern) {
  return [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionAnchorsMatchLines | NSRegularExpressionCaseInsensitive error:nil];
}

static BOOL Matches(NSString *text, NSString *pattern) {
  return [Pattern(pattern) firstMatchInString:text options:0 range:NSMakeRange(0, text.length)] != nil;
}

// The first of `places`, each on a line of its own
static NSString *Listed(NSString *title, NSString *places) {
  places = [Pattern(@"^ +(in |/.*(\\.noindex|/Build/Products)/)?") stringByReplacingMatchesInString:places options:0 range:NSMakeRange(0, places.length) withTemplate:@""];
  NSMutableOrderedSet<NSString *> *all = [NSMutableOrderedSet orderedSetWithArray:[places componentsSeparatedByString:@"\n"]];
  BOOL cut = [all containsObject:@"..."];
  [all removeObject:@"..."];
  NSArray<NSString *> *first = [all.array subarrayWithRange:NSMakeRange(0, MIN(PLACES, all.count))];
  if (cut || all.count > PLACES) {
    first = [first arrayByAddingObject:cut ? @"and more" : [NSString stringWithFormat:@"and %lu more", all.count - PLACES]];
  }
  return [title stringByAppendingFormat:@"\n    %@", [first componentsJoinedByString:@"\n    "]];
}

NSArray<NSDictionary *> *SRExplainLinker(NSArray<NSDictionary *> *diagnostics, NSString *said) {
  NSString *general = @"^(linker command failed with exit code .*|undefined symbol: .*|\\d+ duplicate symbols?)$";
  NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
  for (NSDictionary *diagnostic in diagnostics) {
    if (!Matches(diagnostic[@"message"], general)) {
      [result addObject:diagnostic];
    }
  }
  if (result.count == diagnostics.count) {
    return diagnostics;
  }
  NSMutableOrderedSet<NSString *> *undefined = [NSMutableOrderedSet orderedSet], *duplicate = [NSMutableOrderedSet orderedSet], *other = [NSMutableOrderedSet orderedSet];
  BOOL explained = NO;
  NSRegularExpression *symbols = Pattern(@"^(?:  \"(.*)\", referenced from:|duplicate symbol '(.*)' in:)((?:\\n {4,}.*)+)(\\n   NOTE: .*)?|^ld: (?!warning|error|symbol\\(s\\) not|\\d+ dup)(.*)$");
  for (NSTextCheckingResult *match in [symbols matchesInString:said options:0 range:NSMakeRange(0, said.length)]) {
    NSString * (^part)(NSUInteger) = ^(NSUInteger i) {
      return [match rangeAtIndex:i].location == NSNotFound ? nil : [said substringWithRange:[match rangeAtIndex:i]];
    };
    explained = YES;
    if (part(1)) {
      NSString *listed = Listed([NSString stringWithFormat:@"undefined symbol %@, referenced from:", part(1)], [part(3) substringFromIndex:1]);
      [undefined addObject:[listed stringByAppendingString:part(4) ?: @""]];
    } else if (part(2)) {
      [duplicate addObject:Listed([NSString stringWithFormat:@"duplicate symbol %@ in:", part(2)], [part(3) substringFromIndex:1])];
    } else if (!Matches([[result valueForKey:@"message"] componentsJoinedByString:@"\n"], [NSRegularExpression escapedPatternForString:part(5)])) {
      [other addObject:part(5)];   // such as a library that isn't there
    }
  }
  for (NSMutableOrderedSet<NSString *> *messages in @[ undefined, duplicate, other ]) {
    if (messages.count > SYMBOLS) {
      NSRange rest = NSMakeRange(SYMBOLS, messages.count - SYMBOLS);
      NSString *what = messages == undefined ? @"undefined symbol(s)" : messages == duplicate ? @"duplicate symbol(s)" : @"error(s) of the linker";
      [messages replaceObjectsInRange:rest withObjects:(id[]){ [NSString stringWithFormat:@"%lu more %@", rest.length, what] } count:1];
    }
    for (NSString *message in messages) {
      [result addObject:@{ @"kind" : @"error", @"message" : message }];
    }
  }
  return explained ? result : diagnostics;
}
