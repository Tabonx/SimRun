#import "closed.h"
#include "skyroomd_proto.h"
#include <dlfcn.h>
#include <sys/mount.h>

NSArray<NSString *> *SRClosedFolders(void) {
  char data[1024];
  skyroomd_data_path(data, sizeof data);
  NSMutableArray *folders = [NSMutableArray arrayWithObjects:@(data), @"/Volumes", nil];
  for (NSString *folder in @[ @"Library/Containers", @"Library/Group Containers", @"Library/Preferences", @"Library/Keychains", @"Library/Mobile Documents",
                              @"Library/CloudStorage", @"Desktop", @"Documents", @"Downloads", @"Pictures", @"Movies", @"Music" ]) {
    [folders addObject:[@(skyroomd_home()) stringByAppendingPathComponent:folder]];
  }
  return folders;
}

NSString *SRRealPath(NSString *path) {
  char real[PATH_MAX];
  if (path.length < 2) {
    return path;
  }
  if (realpath(path.fileSystemRepresentation, real)) {
    return @(real);
  }
  return [SRRealPath(path.stringByDeletingLastPathComponent) stringByAppendingPathComponent:path.lastPathComponent];
}
static NSString *Folder(NSString *path) {
  NSString *real = SRRealPath(path).lowercaseString;
  return [real hasSuffix:@"/"] ? real : [real stringByAppendingString:@"/"];
}
static NSString *FolderOf(NSString *path, NSArray<NSString *> *folders) {
  NSString *real = Folder(path);
  for (NSString *folder in folders) {
    if ([real hasPrefix:Folder(folder)]) {
      return folder;
    }
  }
  return nil;
}
BOOL SRIsClosed(NSString *path) {
  return FolderOf(path, SRClosedFolders()) != nil;
}
BOOL SRHoldsClosed(NSString *path) {
  for (NSString *folder in SRClosedFolders()) {
    if (FolderOf(folder, @[ path ])) {
      return YES;
    }
  }
  return NO;
}

static BOOL Allowed(NSString *service) {
  static int (*preflight)(CFStringRef, CFDictionaryRef);   // libTCC (private): 0 is allowed
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    void *tcc = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_LAZY);
    preflight = tcc ? dlsym(tcc, "TCCAccessPreflight") : NULL;
  });
  return preflight && !preflight((__bridge CFStringRef)[@"kTCCServiceSystemPolicy" stringByAppendingString:service], NULL);
}
// The permission for what is on another volume, or nil if it takes none.
static NSString *VolumeService(NSString *path) {
  struct statfs fs;
  while (statfs(path.fileSystemRepresentation, &fs)) {
    path = path.stringByDeletingLastPathComponent;
  }
  if (!(fs.f_flags & MNT_LOCAL)) {
    return @"NetworkVolumes";
  }
  NSNumber *internal = nil;
  [[NSURL fileURLWithPath:path] getResourceValue:&internal forKey:NSURLVolumeIsInternalKey error:nil];
  return internal.boolValue ? nil : @"RemovableVolumes";
}
BOOL SRNeedsConsent(NSString *path) {
  char data[1024];
  skyroomd_data_path(data, sizeof data);
  if (FolderOf(path, @[ [@(data) stringByAppendingPathComponent:@"guarded"] ])) {   // only the checks have it: macOS asks nobody about it
    return YES;
  }
  NSDictionary<NSString *, NSString *> *services = @{
    @"Desktop": @"DesktopFolder", @"Documents": @"DocumentsFolder", @"Downloads": @"DownloadsFolder",
    @"Library/Mobile Documents": @"AllFiles", @"Library/CloudStorage": @"AllFiles", @"Library/Containers": @"AllFiles", @"Library/Group Containers": @"AllFiles",
  };
  NSMutableDictionary *folders = [NSMutableDictionary dictionary];
  for (NSString *folder in services) {
    folders[[@(skyroomd_home()) stringByAppendingPathComponent:folder]] = services[folder];
  }
  NSString *service = folders[FolderOf(path, folders.allKeys) ?: @""] ?: (FolderOf(path, @[ @"/Volumes" ]) ? VolumeService(SRRealPath(path)) : nil);
  return service && !Allowed(service) && !Allowed(@"AllFiles");
}
NSString *SRProblemWithPaths(NSArray<NSString *> *paths) {
  for (NSString *path in paths) {
    if (path.absolutePath && SRNeedsConsent(path)) {
      return [NSString stringWithFormat:@"%@ is in a folder that macOS guards, such as Documents, and SkyRoom has no access to it. Put it into another one, or give "
                                         "SkyRoom Full Disk Access in System Settings > Privacy & Security and start it again", path];
    }
  }
  return nil;
}
