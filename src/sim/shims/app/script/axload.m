// axload.m — loading UIKit's accessibility support, and only what the screen needs of it (scripting.md has the
// measurements).
//
// UIKit's accessibility is a set of bundles (/System/Library/AccessibilityBundles), one per framework, that give the
// framework's classes their accessibility. With accessibility on, UIKit loads UIKit.axbundle and then, in the
// background, the bundle of every framework in the process, most of which UIKit.axbundle itself has just brought in:
// seconds. Here UIKit.axbundle and the libraries it needs are loaded off the main thread, and then only the bundles of
// frameworks whose classes are on the screen (SRAXNeed), when they first are.
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include "script.h"

static NSString *const kBundleDir = @"/System/Library/AccessibilityBundles";

static Class gLoader;                                     // UIKit.axbundle's principal class: a UIAccessibilityLoader
static NSMutableDictionary<NSString *, NSArray<NSString *> *> *gBundlesOf;   // framework -> its bundles not loaded yet
static BOOL gInformationStale;

static NSString *SRBundlePath(NSString *name) {
  NSString *root = @(getenv("SIMULATOR_ROOT") ?: getenv("DYLD_ROOT_PATH") ?: "");
  return [NSString stringWithFormat:@"%@%@/%@.axbundle", root, kBundleDir, name];
}

static id SRSend(id target, NSString *selector) {
  return ((id (*)(id, SEL))objc_msgSend)(target, NSSelectorFromString(selector));
}
static void SRCall(id target, NSString *selector) {
  ((void (*)(id, SEL))objc_msgSend)(target, NSSelectorFromString(selector));
}
static void SRSet(id target, NSString *selector, id value) {
  ((void (*)(id, SEL, id))objc_msgSend)(target, NSSelectorFromString(selector), value);
}

// ---------------------------------------------------------------- UIKit.axbundle, off the main thread
static uint64_t SRFrames(void) {
  uint64_t (*count)(void) = SRFrameCountFunction();
  return count ? count() : 1;
}

static void SRAXPreload(void);

void SRAXPreloadAfterFirstFrame(void) {
  if (SRFrames()) {
    SRAXPreload();
    return;
  }
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    SRAXPreloadAfterFirstFrame();
  });
}

static dispatch_block_t gPreload;

static void SRAXPreload(void) {
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    // out of the way of the rest of the app's launch, until SRAXStart waits for it and lends it the main thread's priority
    gPreload = dispatch_block_create(0, ^{
      double t = SRNowMS();
      SRLoadJavaScriptCore();   // first: a script that only asks something needs no more
      void *h = dlopen([SRBundlePath(@"UIKit") stringByAppendingString:@"/UIKit"].fileSystemRepresentation, RTLD_NOW);
      VLOG("accessibility preloaded in %.1f ms%s", SRNowMS() - t, h ? "" : " (failed)");
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), gPreload);
  });
}

// ---------------------------------------------------------------- the bundles of the frameworks on the screen
// mainbundles.axbundlemap: { items: [{ name, platforms: ["iOS"…], target: { name, type }, loadOrder? }] }
static NSMutableDictionary *SRReadBundleMap(void) {
  BOOL watch = [UIDevice.currentDevice.model hasPrefix:@"Apple Watch"];
  NSMutableDictionary *map = [NSMutableDictionary dictionary];
  for (NSString *file in @[ @"mainbundles", @"watchbundles" ]) {
    NSString *path = [SRBundlePath(@"x").stringByDeletingLastPathComponent stringByAppendingFormat:@"/%@.axbundlemap", file];
    NSData *json = [NSData dataWithContentsOfFile:path];
    NSDictionary *root = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;
    for (NSDictionary *item in root[@"items"]) {
      NSString *target = item[@"target"][@"name"], *type = item[@"target"][@"type"], *name = item[@"name"];
      if (target && name && [type isEqual:@"framework"] && [item[@"platforms"] containsObject:watch ? @"watchOS" : @"iOS"]) {
        map[target] = [map[target] ?: @[] arrayByAddingObject:name];
      }
    }
  }
  [map removeObjectForKey:@"UIKit"];
  return map;
}

static void SRLoadBundlesOf(NSString *framework) {
  NSArray *names = gBundlesOf[framework];
  [gBundlesOf removeObjectForKey:framework];
  for (NSString *name in names) {
    double t = SRNowMS();
    NSBundle *b = [NSBundle bundleWithPath:SRBundlePath(name)];
    Class principal = [b load] ? b.principalClass : Nil;
    if ([principal respondsToSelector:NSSelectorFromString(@"accessibilityInitializeBundle")]) {
      SRCall(principal, @"accessibilityInitializeBundle");
      gInformationStale = YES;
    }
    VLOG("%s.axbundle for %s in %.1f ms", name.UTF8String, framework.UTF8String, SRNowMS() - t);
  }
}

// The image a class comes from. A specialized Swift generic class (SwiftUI's hosting views) is made at runtime and has
// none, but its methods do.
static const char *SRImageOf(Class c) {
  const char *image = class_getImageName(c);
  if (image) {
    return image;
  }
  unsigned n = 0;
  Method *methods = class_copyMethodList(c, &n);
  Dl_info info = {0};
  if (n) {
    dladdr((const void *)method_getImplementation(methods[0]), &info);
  }
  free(methods);
  return info.dli_fname;
}

BOOL SRAXNeed(id object) {
  static NSMutableSet<Class> *seen;
  if (!gBundlesOf.count) {
    return NO;
  }
  if (!seen) {
    seen = [NSMutableSet set];
  }
  NSUInteger before = gBundlesOf.count;
  for (Class c = object_getClass(object); c && ![seen containsObject:c]; c = class_getSuperclass(c)) {
    [seen addObject:c];
    const char *image = SRImageOf(c);
    if (image) {
      SRLoadBundlesOf(@(image).lastPathComponent);
    }
  }
  return gBundlesOf.count != before;
}

// What bundles set up on the views that exist already (_accessibilityLoadAccessibilityInformation), which UIKit does
// half a second after the last bundle has loaded.
void SRAXUpdateInformation(void) {
  if (!gInformationStale) {
    return;
  }
  gInformationStale = NO;
  id loader = SRSend(NSClassFromString(@"UIAccessibilityInformationLoader"), @"sharedInstance");
  ((void (*)(id, SEL, BOOL))objc_msgSend)(loader, NSSelectorFromString(@"_loadAccessibilityInformationOnMainThread:"), NO);
}

// ---------------------------------------------------------------- turning it on
// UIKit.axbundle installs half of its categories on UIKit's classes (UIStepper's among them) a second after it has
// loaded. Replaces -[AXValidationManager installSafeCategories:afterDelay:validationTargetName:overrideProcessName:]
// with one that doesn't wait.
static void SRInstallCategoriesNow(id self, SEL _cmd, void (^install)(id manager), double delay, NSString *target, NSString *process) {
  if (!install) {
    return;
  }
  SRCall(self, @"_resetState");
  SRSet(self, @"setOverrideProcessName:", process);
  SRSet(self, @"setValidationTargetName:", target ?: process);
  install(self);
  SRCall(self, @"_clearState");
}

BOOL SRAXInstallCategoriesAtOnce(void) {
  Method delayed = class_getInstanceMethod(NSClassFromString(@"AXValidationManager"),
                                           NSSelectorFromString(@"installSafeCategories:afterDelay:validationTargetName:overrideProcessName:"));
  if (delayed) {
    method_setImplementation(delayed, (IMP)SRInstallCategoriesNow);
  }
  return delayed != NULL;
}

static BOOL SRResponds(NSString *cls, BOOL classMethod, NSString *selector) {
  Class c = NSClassFromString(cls);
  return classMethod ? [c respondsToSelector:NSSelectorFromString(selector)] : [c instancesRespondToSelector:NSSelectorFromString(selector)];
}

BOOL SRAXStart(void) {
  if (getenv("SCRIPT_AX_FULL")) {
    return NO;
  }
  double t = SRNowMS();
  id app = UIApplication.sharedApplication;
  NSMutableDictionary *map = SRReadBundleMap();
  if (!map.count || !SRResponds(@"UIApplication", NO, @"_accessibilityBundlePrincipalClass")) {
    return NO;
  }
  SRAXPreload();
  dispatch_block_wait(gPreload, DISPATCH_TIME_FOREVER);
  gLoader = SRSend(app, @"_accessibilityBundlePrincipalClass");
  if (![gLoader respondsToSelector:NSSelectorFromString(@"_accessibilityStartServer")] ||
      !SRResponds(@"AXCodeLoader", YES, @"defaultLoader") ||
      !SRResponds(@"AXCodeLoader", NO, @"setShouldAutoloadAccessibilityCodeItems:") ||
      !SRResponds(@"UIAccessibilityInformationLoader", YES, @"sharedInstance") ||
      !SRResponds(@"UIAccessibilityInformationLoader", NO, @"_loadAccessibilityInformationOnMainThread:") ||
      !SRAXInstallCategoriesAtOnce()) {
    return NO;
  }
  double loaded = SRNowMS();
  // a loader that says it is loading bundles already is left alone by _accessibilityStartServer
  ((void (*)(id, SEL, BOOL))objc_msgSend)(SRSend(NSClassFromString(@"AXCodeLoader"), @"defaultLoader"),
                                          NSSelectorFromString(@"setShouldAutoloadAccessibilityCodeItems:"), YES);
  SRCall(gLoader, @"_accessibilityStartServer");
  if ([app respondsToSelector:NSSelectorFromString(@"_accessibilityInitialize")]) {   // UIKit.axbundle's, just installed
    SRCall(app, @"_accessibilityInitialize");
  }
  gBundlesOf = map;
  gInformationStale = YES;
  VLOG("accessibility started in %.1f ms (%.1f waiting for UIKit.axbundle)", SRNowMS() - t, loaded - t);
  return YES;
}
