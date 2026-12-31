#import "closed.h"
#include "skyroomd_proto.h"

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
  return [SRRealPath(path) stringByAppendingString:@"/"].lowercaseString;
}
BOOL SRIsClosed(NSString *path) {
  NSString *real = Folder(path);
  for (NSString *folder in SRClosedFolders()) {
    if ([real hasPrefix:Folder(folder)]) {
      return YES;
    }
  }
  return NO;
}
