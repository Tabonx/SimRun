// appdata.m — see appdata.h.
#import "appdata.h"
#include <sys/xattr.h>

static const char kDisposable[] = "dev.simrun.disposable";

NSArray<SRPlatform> *SRPlatforms(void) {
  return @[ SRPlatformIOS, SRPlatformWatchOS ];
}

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

NSSet<NSString *> *SRMakersFor(NSString *identifier, NSString *profile) {
  if ([SREnvironment normalizedProfile:profile]) {
    return nil;
  }
  NSMutableSet *makers = [NSMutableSet setWithObject:identifier];
  for (SRPlatform platform in SRPlatforms()) {
    NSString *record = [[SREnvironment deviceDataDirectoryForPlatform:platform] stringByAppendingFormat:@"/Library/SimRun/Apps/%@", identifier];
    NSString *plugIns = [[NSDictionary dictionaryWithContentsOfFile:record][@"path"] stringByAppendingPathComponent:@"PlugIns"];
    for (NSString *name in plugIns ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:plugIns error:nil] : @[]) {
      NSString *info = [[plugIns stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Info.plist"];
      [makers addObject:[NSDictionary dictionaryWithContentsOfFile:info][@"CFBundleIdentifier"] ?: identifier];
    }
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
uint64_t SRSizeOf(NSString *directory) {
  uint64_t bytes = 0;
  for (NSURL *file in [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:directory] includingPropertiesForKeys:@[ NSURLTotalFileAllocatedSizeKey ] options:0 errorHandler:nil]) {
    NSNumber *size = nil;
    [file getResourceValue:&size forKey:NSURLTotalFileAllocatedSizeKey error:nil];
    bytes += size.unsignedLongLongValue;
  }
  return bytes;
}
