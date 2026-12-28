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

static BOOL sr_supportsAlternateIcons(id self, SEL _cmd) {
  return SRAlternateIcons() != nil;
}

static NSString *sr_alternateIconName(id self, SEL _cmd) {
  return [NSString stringWithContentsOfFile:SRStateFile(@"AlternateIcon") encoding:NSUTF8StringEncoding error:NULL];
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

static void sr_setAlternateIconName(UIApplication *self, SEL _cmd, NSString *name, void (^completion)(NSError *)) {
  NSError *error = !SRAlternateIcons() ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil]
                   : self.applicationState != UIApplicationStateActive ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]
                                                                       : SRSetAlternateIcon(name);
  if (completion) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      completion(error);
    });
  }
}

void SRIconsStart(void) {
  Class app = objc_getClass("UIApplication");
  const struct {
    const char *name;
    IMP answer;
    const char *types;
  } answers[] = { { "supportsAlternateIcons", (IMP)sr_supportsAlternateIcons, "B@:" },
                  { "alternateIconName", (IMP)sr_alternateIconName, "@@:" },
                  { "_setAlternateIconName:completionHandler:", (IMP)sr_setAlternateIconName, "v@:@@?" } };
  for (size_t i = 0; i < sizeof answers / sizeof *answers; i++) {
    Method m = SRMethod(app, sel_registerName(answers[i].name), answers[i].types);
    if (m) {
      method_setImplementation(m, answers[i].answer);
    }
  }
}
