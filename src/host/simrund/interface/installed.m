// installed.m — see installed.h.
#import "installed.h"
#import "device/environment.h"
#include "simrund_proto.h"

static NSString *Home(void) {
  return @(getenv("SIMRUN_PUBLISH_HOME") ?: simrund_home());   // tools/publish
}
static NSString *Share(void) {
  return [Home() stringByAppendingPathComponent:@".local/share/simrun"];
}
NSString *SRRealPath(NSString *path) {
  char real[PATH_MAX];
  return realpath(path.fileSystemRepresentation, real) ? @(real) : path;
}
NSString *SRPublishedApp(void) {
  NSString *app = [Share() stringByAppendingPathComponent:@"current/SimRun.app"];
  return access([app stringByAppendingPathComponent:@"Contents/MacOS/SimRun"].fileSystemRepresentation, X_OK) == 0 ? app : nil;
}
static BOOL IsPublished(void) {
  return [SRRealPath(SRAppBundle().bundlePath) hasPrefix:[SRRealPath(Share()) stringByAppendingString:@"/versions/"]];
}
NSString *SRLastingApp(void) {
  return (IsPublished() ? SRPublishedApp() : nil) ?: SRAppBundle().bundlePath;
}
static BOOL IsCheckout(void) {
  return [SRAppBundle().bundlePath hasSuffix:@"/build/SimRun.app"];
}
NSString *SRAppToOpen(NSArray<NSString *> *args) {
  return (IsCheckout() && ![args containsObject:@"--interface"] ? SRPublishedApp() : nil) ?: SRAppBundle().bundlePath;
}

dispatch_source_t SRWhenPublished(dispatch_block_t block) {
  int folder = IsPublished() ? open(Share().fileSystemRepresentation, O_EVTONLY | O_CLOEXEC) : -1;
  if (folder < 0) {
    return nil;
  }
  dispatch_source_t source = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)folder, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
  dispatch_source_set_event_handler(source, block);
  dispatch_source_set_cancel_handler(source, ^{
    close(folder);
  });
  dispatch_resume(source);
  return source;
}

@implementation SRLoginItem
static NSString *Agent(void) {
  return [Home() stringByAppendingFormat:@"/Library/LaunchAgents/%@.plist", SRAppID()];
}
+ (BOOL)on {
  return [NSFileManager.defaultManager fileExistsAtPath:Agent()];
}
+ (void)setOn:(BOOL)on {
  if (!on) {
    [NSFileManager.defaultManager removeItemAtPath:Agent() error:nil];
    return;
  }
  NSDictionary *agent = @{ @"Label": SRAppID(), @"AssociatedBundleIdentifiers": SRAppID(), @"RunAtLoad": @YES, @"ProcessType": @"Interactive",
                           @"LimitLoadToSessionType": @"Aqua",
                           @"ProgramArguments": @[ [SRLastingApp() stringByAppendingPathComponent:@"Contents/MacOS/SimRun"], @"--interface", @"--quiet", @"--login" ] };
  if ([agent isEqual:[NSDictionary dictionaryWithContentsOfFile:Agent()]]) {
    return;
  }
  [NSFileManager.defaultManager createDirectoryAtPath:Agent().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
  [agent writeToURL:[NSURL fileURLWithPath:Agent()] error:nil];
}
+ (void)update {
  if (self.on && !IsCheckout()) {
    self.on = YES;
  }
}
@end
