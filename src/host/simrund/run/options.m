// options.m — see options.h.
#import "options.h"
#import "device/environment.h"

// { bundle ID: { profile, "default" for that one: the options } }
static NSString *const kKey = @"SRRunOptions";

static NSString *Text(NSDictionary *d, NSString *key) {
  return [d[key] isKindOfClass:NSString.class] ? d[key] : nil;
}
static NSDictionary *Dictionary(NSDictionary *d, NSString *key) {
  return [d[key] isKindOfClass:NSDictionary.class] ? d[key] : nil;
}

@implementation SRRunOptions
- (instancetype)init {
  if ((self = [super init])) {
    _arguments = _environment = @"";
    _variables = [NSMutableDictionary dictionary];
  }
  return self;
}
+ (instancetype)optionsFor:(NSString *)identifier profile:(NSString *)profile {
  NSDictionary *kept = Dictionary([SRDefaults() dictionaryForKey:kKey], identifier);
  NSDictionary *d = Dictionary(kept, profile ?: @"default") ?: Dictionary(kept, @"default");
  SRRunOptions *o = [SRRunOptions new];
  o.runtime = Text(d, @"runtime");
  o.device = Text(d, @"device");
  o.watchApp = [d[@"watchApp"] isEqual:@YES];
  o.arguments = Text(d, @"arguments") ?: @"";
  o.environment = Text(d, @"environment") ?: @"";
  NSDictionary *variables = Dictionary(d, @"variables");
  for (NSString *name in variables) {
    o.variables[name] = Text(variables, name);
  }
  return o;
}
+ (void)set:(NSDictionary *)options for:(NSString *)identifier profile:(NSString *)profile {
  NSMutableDictionary *all = [[SRDefaults() dictionaryForKey:kKey] mutableCopy] ?: [NSMutableDictionary dictionary];
  NSMutableDictionary *app = [Dictionary(all, identifier) mutableCopy] ?: [NSMutableDictionary dictionary];
  app[profile ?: @"default"] = options;
  all[identifier] = app.count ? app : nil;
  [SRDefaults() setObject:all forKey:kKey];
}
+ (void)forget:(NSString *)identifier profile:(NSString *)profile {
  [self set:nil for:identifier profile:profile];
}
- (void)keepFor:(NSString *)identifier profile:(NSString *)profile {
  NSMutableDictionary *d = [@{ @"arguments": _arguments, @"environment": _environment, @"variables": _variables, @"watchApp": @(_watchApp) } mutableCopy];
  d[@"runtime"] = _runtime;
  d[@"device"] = _device;
  [SRRunOptions set:d for:identifier profile:profile];
}

- (NSArray<NSString *> *)words {
  NSMutableArray *words = [NSMutableArray array];
  NSMutableString *word = nil;
  unichar quote = 0;
  for (NSUInteger i = 0; i < _arguments.length; i++) {
    unichar c = [_arguments characterAtIndex:i];
    if (c == quote && quote) {
      quote = 0;
      continue;
    }
    if (!quote && [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c]) {
      word = nil;
      continue;
    }
    if (!word) {
      word = [NSMutableString string];
      [words addObject:word];
    }
    if (!quote && (c == '"' || c == '\'')) {
      quote = c;
      continue;
    }
    if (c == '\\' && quote != '\'' && i + 1 < _arguments.length) {
      c = [_arguments characterAtIndex:++i];
    }
    [word appendFormat:@"%C", c];
  }
  return words;
}
- (NSDictionary *)linesOr:(NSString **)problem {
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *each in [_environment componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
    NSString *line = [each stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSUInteger equals = [line rangeOfString:@"="].location;
    if (equals == NSNotFound || !equals) {
      *problem = line.length ? line : *problem;
      continue;
    }
    found[[line substringToIndex:equals]] = [line substringFromIndex:equals + 1];
  }
  return found;
}
- (NSDictionary *)lines {
  NSString *problem = nil;
  return [self linesOr:&problem];
}
- (NSString *)problem {
  NSString *problem = nil;
  [self linesOr:&problem];
  return problem;
}
@end
