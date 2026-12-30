#import "containers.h"

@implementation SREnvironment (Containers)

+ (NSString *)containerIdentifierForExecutable:(NSString *)executable {
  NSString *dir = executable.stringByDeletingLastPathComponent;
  NSString *ident = nil;
  if ([dir.pathExtension isEqualToString:@"app"]) {
    ident = [NSDictionary dictionaryWithContentsOfFile:[dir stringByAppendingPathComponent:@"Info.plist"]][@"CFBundleIdentifier"];
  }
  if (![ident isKindOfClass:NSString.class] || !ident.length) {
    ident = executable.lastPathComponent;
  }
  return [ident stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
}
+ (NSString *)normalizedProfile:(NSString *)name {
  return !name.length || [name isEqualToString:@"default"] ? nil : name;
}
+ (NSString *)profile:(NSString *)name of:(NSString *)identifier {
  NSString *kept = nil;
  if ((name = [self normalizedProfile:name])) {
    [[NSURL fileURLWithPath:[self containerPathForIdentifier:identifier profile:name]] getResourceValue:&kept forKey:NSURLNameKey error:nil];
  }
  return kept ?: name;
}
+ (BOOL)profile:(NSString *)a isProfile:(NSString *)b {
  a = [self normalizedProfile:a];
  b = [self normalizedProfile:b];
  return a && b ? [a caseInsensitiveCompare:b] == NSOrderedSame : a == b;
}
+ (NSString *)problemWithProfileName:(NSString *)name {
  if (!(name = [self normalizedProfile:name])) {
    return nil;
  }
  NSCharacterSet *bad = [[NSCharacterSet characterSetWithCharactersInString:
      @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._- "] invertedSet];
  if (name.length > 64 || [name rangeOfCharacterFromSet:bad].location != NSNotFound || [name hasPrefix:@"."] ||
      [name hasPrefix:@" "] || [name hasSuffix:@" "]) {
    return [NSString stringWithFormat:@"Invalid profile name \"%@\": use up to 64 letters, digits, spaces, '.', '_' and '-', "
                                       "not starting with '.' or a space", name];
  }
  return nil;
}
+ (NSString *)containerPathForIdentifier:(NSString *)identifier profile:(NSString *)profile {
  NSString *containers = [[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data"];
  if ((profile = [self normalizedProfile:profile])) {
    return [[[containers stringByAppendingPathComponent:@"Profiles"] stringByAppendingPathComponent:identifier] stringByAppendingPathComponent:profile];
  }
  return [[containers stringByAppendingPathComponent:@"Application"] stringByAppendingPathComponent:identifier];
}
+ (NSString *)sharedDirectoryForIdentifier:(NSString *)identifier profile:(NSString *)profile {
  if (![self normalizedProfile:profile]) {
    return [self dataDirectory];
  }
  return [[self containerPathForIdentifier:identifier profile:profile] stringByAppendingPathComponent:@"Library/SkyRoom/Shared/iOS"];
}
+ (NSString *)createContainerForIdentifier:(NSString *)identifier profile:(NSString *)profile {
  NSString *c = [self containerPathForIdentifier:identifier profile:profile];
  for (NSString *sub in @[ @"Documents", @"Library/Caches", @"Library/Preferences", @"tmp" ]) {
    [NSFileManager.defaultManager createDirectoryAtPath:[c stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];
  }
  return c;
}

+ (NSArray<NSString *> *)containerIdentifiers {
  NSString *containers = [[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data"];
  NSMutableSet *ids = [NSMutableSet set];
  for (NSString *sub in @[ @"Application", @"Profiles" ]) {
    for (NSString *d in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[containers stringByAppendingPathComponent:sub] error:nil]) {
      if (![d hasPrefix:@"."]) {
        [ids addObject:d];
      }
    }
  }
  return [ids.allObjects sortedArrayUsingSelector:@selector(compare:)];
}
+ (NSArray<NSString *> *)profilesForIdentifier:(NSString *)identifier {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSMutableArray *out = [NSMutableArray array];
  BOOL dir = NO;
  if ([fm fileExistsAtPath:[self containerPathForIdentifier:identifier profile:nil] isDirectory:&dir] && dir) {
    [out addObject:@"default"];
  }
  NSString *profiles = [[[self dataDirectory] stringByAppendingPathComponent:@"Containers/Data/Profiles"] stringByAppendingPathComponent:identifier];
  for (NSString *p in [[fm contentsOfDirectoryAtPath:profiles error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
    if (![p hasPrefix:@"."] && [fm fileExistsAtPath:[profiles stringByAppendingPathComponent:p] isDirectory:&dir] && dir) {
      [out addObject:p];
    }
  }
  return out;
}

@end
