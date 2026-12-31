#import "containers.h"
#import "apps/appinfo.h"

static NSString *Containers(NSString *identifier) {
  NSString *all = [[SREnvironment dataDirectory] stringByAppendingPathComponent:@"Containers/Data"];
  return [identifier hasPrefix:SR_MAC_IDENTIFIER] ? [all stringByAppendingPathComponent:@"Mac"] : all;
}
static NSString *FolderName(NSString *identifier) {
  return [identifier hasPrefix:SR_MAC_IDENTIFIER] ? [identifier substringFromIndex:SR_MAC_IDENTIFIER.length] : identifier;
}

@implementation SREnvironment (Containers)

+ (NSString *)containerIdentifierForExecutable:(NSString *)executable {
  NSString *dir = executable.stringByDeletingLastPathComponent;
  BOOL inMacApp = [dir hasSuffix:@".app/Contents/MacOS"], mac = inMacApp || [SRAppInfo isMacExecutable:executable];
  NSString *info = inMacApp ? [dir.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Info.plist"]
                   : [dir.pathExtension isEqualToString:@"app"] ? [dir stringByAppendingPathComponent:@"Info.plist"] : nil;
  NSString *ident = info ? [NSDictionary dictionaryWithContentsOfFile:info][@"CFBundleIdentifier"] : nil;
  if (![ident isKindOfClass:NSString.class] || !ident.length) {
    ident = executable.lastPathComponent;
  }
  return [mac ? SR_MAC_IDENTIFIER : @"" stringByAppendingString:[ident stringByReplacingOccurrencesOfString:@"/" withString:@"_"]];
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
  NSString *containers = Containers(identifier), *name = FolderName(identifier);
  if ((profile = [self normalizedProfile:profile])) {
    return [[[containers stringByAppendingPathComponent:@"Profiles"] stringByAppendingPathComponent:name] stringByAppendingPathComponent:profile];
  }
  return [[containers stringByAppendingPathComponent:@"Application"] stringByAppendingPathComponent:name];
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
  if ([identifier hasPrefix:SR_MAC_IDENTIFIER]) {
    for (NSString *sub in @[ @"Desktop", @"Downloads", @"Library/Application Support" ]) {
      [NSFileManager.defaultManager createDirectoryAtPath:[c stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];
    }
    // the user's language, appearance…, as they are now
    NSString *global = @"Library/Preferences/.GlobalPreferences.plist";
    [[NSData dataWithContentsOfFile:[RealHome() stringByAppendingPathComponent:global]] writeToFile:[c stringByAppendingPathComponent:global] atomically:YES];
  }
  return c;
}

+ (NSArray<NSString *> *)containerIdentifiers {
  NSMutableSet *ids = [NSMutableSet set];
  for (NSString *platform in @[ @"", SR_MAC_IDENTIFIER ]) {
    for (NSString *sub in @[ @"Application", @"Profiles" ]) {
      for (NSString *d in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[Containers(platform) stringByAppendingPathComponent:sub] error:nil]) {
        if (![d hasPrefix:@"."]) {
          [ids addObject:[platform stringByAppendingString:d]];
        }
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
  NSString *profiles = [[Containers(identifier) stringByAppendingPathComponent:@"Profiles"] stringByAppendingPathComponent:FolderName(identifier)];
  for (NSString *p in [[fm contentsOfDirectoryAtPath:profiles error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
    if (![p hasPrefix:@"."] && [fm fileExistsAtPath:[profiles stringByAppendingPathComponent:p] isDirectory:&dir] && dir) {
      [out addObject:p];
    }
  }
  return out;
}

@end
