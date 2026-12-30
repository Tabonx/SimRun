// installed — what LaunchServices would know of the app if there were lsd. The daemons' libraries (locationd.dylib and
// storekitd.dylib) find an app by its identifier in Library/SkyRoom/Apps, and the app itself is told its vendor's
// identifier of the device: UIDevice.identifierForVendor, which purchases are signed for too.
#import <Foundation/Foundation.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

// Apps that aren't from the App Store are of one vendor if their identifiers differ in the last component only.
static NSString *SRVendorIdentifier(NSString *directory, NSString *identifier) {
  NSString *vendor = identifier.stringByDeletingPathExtension;
  for (NSString *other in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL]) {
    if ([other.stringByDeletingPathExtension isEqual:vendor]) {
      NSString *known = [NSDictionary dictionaryWithContentsOfFile:[directory stringByAppendingPathComponent:other]][@"vendor"];
      if (known) {
        return known;
      }
    }
  }
  return NSUUID.UUID.UUIDString;
}

void SRInstalledStart(void) {
  NSBundle *app = NSBundle.mainBundle;
  NSString *shared = NSProcessInfo.processInfo.environment[@"SIMULATOR_SHARED_RESOURCES_DIRECTORY"];
  if (!app.bundleIdentifier || !shared) {
    return;
  }
  NSString *directory = [shared stringByAppendingPathComponent:@"Library/SkyRoom/Apps"];
  [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
  NSString *vendor = SRVendorIdentifier(directory, app.bundleIdentifier);
  [@{@"path" : app.bundlePath, @"container" : NSHomeDirectory(), @"vendor" : vendor}
      writeToFile:[directory stringByAppendingPathComponent:app.bundleIdentifier]
       atomically:YES];
  SRReplace(objc_getClass("LSApplicationWorkspace"), sel_registerName("deviceIdentifierForVendor"), ^NSUUID *(id workspace) {
    return [[NSUUID alloc] initWithUUIDString:vendor];
  });
}
