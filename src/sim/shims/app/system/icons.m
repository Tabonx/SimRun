// icons — UIApplication's alternate icons, which lsd and SpringBoard would keep: the app is told of its choice, and the
// alert iOS shows about it is left out.
#import <UIKit/UIKit.h>
#import "hook.h"
#import <objc/runtime.h>
#import "app.h"
#import "system/system.h"

static id SRAlternateIcons(void) {   // a dictionary by name, or an array of names
  NSDictionary *icons = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleIcons"];
  return [icons isKindOfClass:NSDictionary.class] ? icons[@"CFBundleAlternateIcons"] : nil;
}

static NSError *SRSetAlternateIcon(NSString *name) {
  id icons = SRAlternateIcons();
  if (name && ![icons isKindOfClass:NSDictionary.class] ? ![icons containsObject:name] : name && !icons[name]) {
    NSError *reason = [NSError errorWithDomain:@"LSApplicationWorkspaceErrorDomain" code:-105
                                      userInfo:@{ NSLocalizedDescriptionKey: @"iconName not found in CFBundleAlternateIcons entry" }];
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError userInfo:@{ NSUnderlyingErrorKey: reason }];
  }
  NSError *error = nil;
  NSString *file = SRStateFile(@"AlternateIcon");
  if (name) {
    [name writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:&error];
  } else {
    [NSFileManager.defaultManager removeItemAtPath:file error:NULL];
  }
  return error;
}

static void SRChooseIcon(UIApplication *app, NSString *name, void (^completion)(NSError *)) {
  NSError *error = !SRAlternateIcons()                                ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil]
                   : app.applicationState != UIApplicationStateActive ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]
                                                                      : SRSetAlternateIcon(name);
  if (completion) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      completion(error);
    });
  }
}

void SRIconsStart(void) {
  SRReplace(UIApplication.class, @selector(supportsAlternateIcons), ^BOOL(id app) {
    return SRAlternateIcons() != nil;
  });
  SRReplace(UIApplication.class, @selector(alternateIconName), ^NSString *(id app) {
    return [NSString stringWithContentsOfFile:SRStateFile(@"AlternateIcon") encoding:NSUTF8StringEncoding error:NULL];
  });
  SRReplace(UIApplication.class, sel_registerName("_setAlternateIconName:completionHandler:"), ^(UIApplication *app, NSString *name, void (^completion)(NSError *)) {
    SRChooseIcon(app, name, completion);
  });
}
