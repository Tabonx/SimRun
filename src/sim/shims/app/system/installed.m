// installed — what LaunchServices would know of the app if there were lsd. The daemons' libraries (locationd.dylib and
// storekitd.dylib) find an app by its identifier in Library/SimRun/Apps, and the app itself is told its vendor's
// identifier of the device: UIDevice.identifierForVendor, which purchases are signed for too.
#import <Foundation/Foundation.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

static NSString *gVendor;
static id sr_deviceIdentifierForVendor(id self, SEL _cmd) {
  return [[NSUUID alloc] initWithUUIDString:gVendor];
}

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
  NSString *directory = [shared stringByAppendingPathComponent:@"Library/SimRun/Apps"];
  [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
  gVendor = SRVendorIdentifier(directory, app.bundleIdentifier);
  [@{ @"path": app.bundlePath, @"container": NSHomeDirectory(), @"vendor": gVendor }
      writeToFile:[directory stringByAppendingPathComponent:app.bundleIdentifier] atomically:YES];
  Method vendor = SRMethod(objc_getClass("LSApplicationWorkspace"), sel_registerName("deviceIdentifierForVendor"), "@@:");
  if (vendor) {
    method_setImplementation(vendor, (IMP)sr_deviceIdentifierForVendor);
  }
}
