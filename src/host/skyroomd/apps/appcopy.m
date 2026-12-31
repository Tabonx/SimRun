// appcopy.m — see appcopy.h.
#import "appcopy.h"
#include <copyfile.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <sys/xattr.h>

NSString *SRInfoPlistOf(NSString *bundle) {
  for (NSString *place in @[ @"Info.plist", @"Resources/Info.plist" ]) {   // Resources/: of a macOS framework
    NSString *path = [bundle stringByAppendingPathComponent:place];
    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
      return path;
    }
  }
  return [bundle stringByAppendingPathComponent:@"Contents/Info.plist"];
}
NSString *SRExecutableOf(NSString *bundle) {
  NSString *info = SRInfoPlistOf(bundle), *name = [NSDictionary dictionaryWithContentsOfFile:info][@"CFBundleExecutable"];
  if (![name isKindOfClass:NSString.class] || !name.length) {
    return nil;
  }
  BOOL mac = [info.stringByDeletingLastPathComponent.lastPathComponent isEqual:@"Contents"];
  return [[bundle stringByAppendingPathComponent:mac ? @"Contents/MacOS" : @""] stringByAppendingPathComponent:name];
}

static BOOL IsMachO(NSString *path) {
  uint32_t magic = 0;
  FILE *f = fopen(path.fileSystemRepresentation, "rb");
  if (!f) {
    return NO;
  }
  size_t n = fread(&magic, sizeof magic, 1, f);
  fclose(f);
  return n == 1 && (magic == MH_MAGIC_64 || magic == MH_MAGIC || magic == FAT_CIGAM || magic == FAT_CIGAM_64);
}

// Signs `path` ad hoc; nil, or codesign's complaint.
static NSString *Sign(NSString *path) {
  NSTask *t = [NSTask new];
  t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/codesign"];
  t.arguments = @[ @"--force", @"--sign", @"-", @"--timestamp=none", path ];
  NSPipe *err = [NSPipe pipe];
  t.standardOutput = NSFileHandle.fileHandleWithNullDevice;
  t.standardError = err;
  NSError *e;
  if (![t launchAndReturnError:&e]) {
    return e.localizedDescription;
  }
  NSData *msg = [err.fileHandleForReading readDataToEndOfFile];
  [t waitUntilExit];
  if (t.terminationStatus == 0) {
    return nil;
  }
  NSString *s = [[NSString alloc] initWithData:msg encoding:NSUTF8StringEncoding];
  return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"codesign failed";
}

// Signs the loose code first, for bundles sign their own executable, then the bundles from the deepest up: a bundle's seal covers what
// it contains. Those at one depth don't contain each other, so they sign in parallel.
static NSString *SignAll(NSString *copy, NSArray<NSString *> *machOs, NSArray<NSString *> *bundles) {
  NSMutableSet<NSString *> *executables = [NSMutableSet set];
  for (NSString *b in bundles) {
    NSString *exe = SRExecutableOf(b).stringByResolvingSymlinksInPath;   // Versions/A/ of a macOS framework
    if (exe) {
      [executables addObject:exe];
    }
  }
  NSMutableArray<NSArray<NSString *> *> *levels = [NSMutableArray array];
  [levels addObject:[machOs filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *p, id b) {
    return ![executables containsObject:p.stringByResolvingSymlinksInPath];
  }]]];
  NSMutableDictionary<NSNumber *, NSMutableArray *> *byDepth = [NSMutableDictionary dictionary];
  for (NSString *b in bundles) {
    NSNumber *depth = @(b.pathComponents.count);
    if (!byDepth[depth]) {
      byDepth[depth] = [NSMutableArray array];
    }
    [byDepth[depth] addObject:b];
  }
  for (NSNumber *depth in [byDepth.allKeys sortedArrayUsingSelector:@selector(compare:)].reverseObjectEnumerator) {
    [levels addObject:byDepth[depth]];
  }
  for (NSArray<NSString *> *level in levels) {
    NSMutableArray *failures = [NSMutableArray array];
    dispatch_apply(level.count, DISPATCH_APPLY_AUTO, ^(size_t i) {
      NSString *why = Sign(level[i]);
      if (why) {
        @synchronized (failures) {
          [failures addObject:[NSString stringWithFormat:@"%@: %@", [level[i] substringFromIndex:copy.stringByDeletingLastPathComponent.length + 1], why]];
        }
      }
    });
    if (failures.count) {
      return [@"codesign failed for " stringByAppendingString:[failures componentsJoinedByString:@"; "]];
    }
  }
  return nil;
}

NSString *SRCopyApp(NSString *app, NSString *copy, BOOL (^leavesOut)(NSString *folder), NSString *(^change)(NSString *path, BOOL machO)) {
  NSFileManager *fm = NSFileManager.defaultManager;
  if (copyfile(app.fileSystemRepresentation, copy.fileSystemRepresentation, NULL, COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE) != 0) {
    return [NSString stringWithFormat:@"can't copy it to %@: %s", copy.stringByDeletingLastPathComponent, strerror(errno)];
  }
  NSMutableArray<NSString *> *machOs = [NSMutableArray array], *bundles = [NSMutableArray arrayWithObject:copy];
  NSDirectoryEnumerator *e = [fm enumeratorAtPath:copy];
  for (NSString *rel in e) {
    NSString *path = [copy stringByAppendingPathComponent:rel], *name = rel.lastPathComponent;
    removexattr(path.fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
    if ([e.fileAttributes.fileType isEqualToString:NSFileTypeDirectory]) {
      if ([name isEqualToString:@"_CodeSignature"] || leavesOut(rel)) {
        [e skipDescendants];
        [fm removeItemAtPath:path error:nil];
      } else if ([@[ @"app", @"appex", @"framework", @"xpc" ] containsObject:name.pathExtension]) {
        [bundles addObject:path];
      }
      continue;
    }
    if (![e.fileAttributes.fileType isEqualToString:NSFileTypeRegular]) {
      continue;
    }
    if ([@[ @"embedded.mobileprovision", @"embedded.provisionprofile" ] containsObject:name]) {
      [fm removeItemAtPath:path error:nil];
      continue;
    }
    BOOL machO = IsMachO(path);
    NSString *problem = change(path, machO);
    if (problem) {
      return problem;
    }
    if (machO) {
      [machOs addObject:path];
    }
  }
  removexattr(copy.fileSystemRepresentation, "com.apple.quarantine", XATTR_NOFOLLOW);
  return SignAll(copy, machOs, bundles);
}
