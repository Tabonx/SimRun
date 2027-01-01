// appdata.m — see appdata.h.
#import "appdata.h"
#include <sys/xattr.h>
#include "keychain.h"
#import "closed/closed.h"
#import "device/containers.h"

static const char kDisposable[] = "com.tabonx.skyroom.disposable";

NSString *SRStatesOf(NSString *identifier) {
  return [[[SREnvironment dataDirectory] stringByAppendingPathComponent:@"States"] stringByAppendingPathComponent:identifier];
}
NSDictionary *SRStateNamed(NSString *name, NSString *identifier) {
  NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[[SRStatesOf(identifier) stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Info.plist"]];
  return info ? @{ @"id": identifier, @"name": name, @"savedAt": info[@"savedAt"] ?: NSDate.distantPast, @"profile": info[@"profile"] ?: @"default" } : nil;
}
NSArray<NSDictionary *> *SRSavedStates(NSString *identifier) {
  NSMutableArray *states = [NSMutableArray array];
  NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:SRStatesOf(identifier) error:nil];
  for (NSString *name in [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
    NSDictionary *state = SRStateNamed(name, identifier);
    if (state) {
      [states addObject:state];
    }
  }
  return states;
}

NSString *SRPathOfApp(NSString *identifier) {
  NSString *record = [[SREnvironment dataDirectory] stringByAppendingFormat:@"/Library/SkyRoom/Apps/%@", identifier];
  return [NSDictionary dictionaryWithContentsOfFile:record][@"path"];
}
NSString *SRProblemWithMakers(NSString *identifier, NSString *profile) {
  NSString *closed = [SREnvironment normalizedProfile:profile] ? nil : SRProblemWithPaths(@[ SRPathOfApp(identifier) ?: @"" ]);
  return [closed stringByAppendingString:@". If the app has moved, run it once from its new place"];
}
NSSet<NSString *> *SRMakersFor(NSString *identifier, NSString *profile) {
  if ([SREnvironment normalizedProfile:profile]) {
    return nil;
  }
  NSMutableSet *makers = [NSMutableSet setWithObject:identifier];
  if (SRProblemWithMakers(identifier, profile)) {
    return makers;
  }
  NSString *plugIns = [SRPathOfApp(identifier) stringByAppendingPathComponent:@"PlugIns"];
  for (NSString *name in plugIns ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:plugIns error:nil] : @[]) {
    NSString *info = [[plugIns stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Info.plist"];
    [makers addObject:[NSDictionary dictionaryWithContentsOfFile:info][@"CFBundleIdentifier"] ?: identifier];
  }
  return makers;
}
NSDictionary<NSString *, NSString *> *SRAppGroupsIn(NSString *directory, NSSet<NSString *> *makers) {
  NSMutableDictionary *found = [NSMutableDictionary dictionary];
  for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
    NSDictionary *m = [NSDictionary dictionaryWithContentsOfFile:[[directory stringByAppendingPathComponent:name] stringByAppendingPathComponent:SRContainerMetadata]];
    if ((!makers || [makers containsObject:m[@"MCMMetadataCreator"] ?: @""]) && [m[@"MCMMetadataIdentifier"] isKindOfClass:NSString.class]) {
      found[m[@"MCMMetadataIdentifier"]] = name;
    }
  }
  return found;
}

@implementation SRDataLoss
- (instancetype)initWithIdentifier:(NSString *)identifier profile:(NSString *)profile from:(NSString *)from {
  if (!(self = [super init])) {
    return nil;
  }
  NSString *container = [SREnvironment containerPathForIdentifier:identifier profile:profile];
  _container = [NSFileManager.defaultManager fileExistsAtPath:container] ? container : nil;
  if ([identifier hasPrefix:SR_MAC_IDENTIFIER]) {   // it shares nothing
    return self;
  }
  _problem = SRProblemWithMakers(identifier, profile);
  NSSet *makers = SRMakersFor(identifier, profile);
  NSString *shared = [SREnvironment sharedDirectoryForIdentifier:identifier profile:profile];
  NSString *folder = [shared stringByAppendingPathComponent:SRAppGroupsFolder], *saved = [from stringByAppendingPathComponent:SRStatePart];
  NSMutableDictionary *lost = [SRAppGroupsIn(folder, makers) mutableCopy];
  NSDictionary *all = SRAppGroupsIn(folder, nil);
  for (NSString *group in SRAppGroupsIn([saved stringByAppendingPathComponent:@"Groups"], nil)) {
    lost[group] = all[group];
  }
  _groups = lost;
  NSString *keychain = [shared stringByAppendingPathComponent:@SRKC_FILE];
  if ([NSFileManager.defaultManager fileExistsAtPath:keychain]) {   // reading makes its directory
    NSArray *again = [[NSArray arrayWithContentsOfFile:[saved stringByAppendingPathComponent:@"Keychain.plist"]] valueForKey:@"uuid"] ?: @[];
    __block NSArray *found = nil;
    BOOL read = srkc_transact(keychain, NO, ^BOOL(NSMutableArray<NSMutableDictionary *> *items) {
      found = makers ? [items filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"creator IN %@ OR uuid IN %@", makers, again]] : items;
      return NO;
    });
    _keychainItems = found;
    if (!read && makers) {   // that of a named profile goes with its container
      _problem = [@"The keychain file that apps in Default share can’t be read. Check its permissions, or repair it: " stringByAppendingString:keychain];
    }
  }
  return self;
}
- (BOOL)isNothing {
  return !_container && !_problem && !_groups.count && !_keychainItems.count;
}
@end

BOOL SRIsDisposable(NSString *container) {
  return getxattr(container.fileSystemRepresentation, kDisposable, NULL, 0, 0, 0) >= 0;
}
void SRSetDisposable(NSString *container, BOOL disposable) {
  if (disposable) {
    setxattr(container.fileSystemRepresentation, kDisposable, "", 0, 0, 0);
  } else {
    removexattr(container.fileSystemRepresentation, kDisposable, 0);
  }
}
NSArray<NSDictionary *> *SRKeychainItemsOf(NSString *identifier, NSString *profile) {
  SRDataLoss *all = [[SRDataLoss alloc] initWithIdentifier:identifier profile:profile from:nil];
  NSString *file = [[SREnvironment sharedDirectoryForIdentifier:identifier profile:profile] stringByAppendingPathComponent:@SRKC_FILE];
  if (!all.keychainItems && [NSFileManager.defaultManager fileExistsAtPath:file]) {
    return nil;
  }
  NSMutableArray *found = [NSMutableArray array];
  for (NSDictionary *item in all.keychainItems) {
    NSMutableDictionary *with = [item mutableCopy];
    with[@"file"] = file;
    [found addObject:with];
  }
  return found;
}
uint64_t SRSizeOf(NSString *directory) {
  uint64_t bytes = 0;
  for (NSURL *file in [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:directory] includingPropertiesForKeys:@[ NSURLTotalFileAllocatedSizeKey ] options:0 errorHandler:nil]) {
    NSNumber *size = nil;
    [file getResourceValue:&size forKey:NSURLTotalFileAllocatedSizeKey error:nil];
    bytes += size.unsignedLongLongValue;
  }
  return bytes;
}
