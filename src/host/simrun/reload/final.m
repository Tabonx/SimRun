// A class's method table can't grow in a running app. New code calls a final method directly, so what an edit adds to a
// class is compiled from a copy of the source that says final in front of it.
#import "reload.h"

static NSString *NameOf(NSDictionary *declaration) {
  return declaration[@"name"][@"base_name"][@"name"];
}

static void Collect(NSArray<NSDictionary *> *items, NSString *scope, NSSet<NSString *> *members, NSMutableSet<NSString *> *found, NSMutableIndexSet *offsets) {
  for (NSDictionary *item in items) {
    NSString *kind = item[@"_kind"];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if ([kind isEqual:@"pattern_binding_decl"]) {
      for (NSDictionary *entry in item[@"pattern_entries"]) {
        NSDictionary *pattern = entry[@"pattern"];
        while (pattern && !pattern[@"name"]) {   // `var x: Int` is a typed pattern around a named one
          pattern = pattern[@"sub_pattern"];
        }
        [names addObject:NameOf(pattern) ?: @""];
      }
    } else if (NameOf(item)) {
      [names addObject:NameOf(item)];
    }
    if ([kind isEqual:@"func_decl"] || [kind isEqual:@"pattern_binding_decl"]) {
      for (NSString *name in names) {
        NSString *path = [scope stringByAppendingString:name];
        if ([members containsObject:path]) {
          [found addObject:path];
          [offsets addIndex:[item[@"range"][@"start"] unsignedIntegerValue]];
        }
      }
    } else if ([item[@"members"] isKindOfClass:NSArray.class]) {
      Collect(item[@"members"], [scope stringByAppendingFormat:@"%@.", names.firstObject ?: @""], members, found, offsets);
    }
  }
}

NSData *SRMakeFinal(NSString *source, NSSet<NSString *> *members) {
  NSData *text = [NSData dataWithContentsOfFile:source], *tree;
  NSString *errors;
  if (SRTool(@[ @"/usr/bin/xcrun", @"swift-frontend", @"-dump-parse", @"-dump-ast-format", @"json", source ], &tree, &errors)) {
    return nil;
  }
  NSDictionary *file = [NSJSONSerialization JSONObjectWithData:tree options:0 error:nil];
  NSMutableSet<NSString *> *found = [NSMutableSet set];
  NSMutableIndexSet *offsets = [NSMutableIndexSet indexSet];
  Collect(file[@"items"], @"", members, found, offsets);
  if (![found isEqualToSet:members]) {
    return nil;
  }
  NSMutableData *result = [text mutableCopy];
  [offsets enumerateIndexesWithOptions:NSEnumerationReverse usingBlock:^(NSUInteger offset, BOOL *stop) {
    [result replaceBytesInRange:NSMakeRange(offset, 0) withBytes:"final " length:6];
  }];
  return result;
}
