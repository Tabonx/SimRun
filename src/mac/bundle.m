#import "mac.h"
#import <objc/runtime.h>

// LaunchServices doesn't know the copy of an app that runs here. AppKit and IOSurface ask it how to treat the app, and each time it reads
// through its whole database in the app's process, only to answer what it does for an app that it doesn't know: no.
static BOOL AsksAboutItself(CFURLRef url, CFStringRef key) {
  if (!CFStringHasPrefix(key, CFSTR("_NSURLApplicationPrefers")) && !CFStringHasPrefix(key, CFSTR("_kLSURLApplicationPrefers"))) {
    return NO;
  }
  CFURLRef its = CFBundleCopyBundleURL(CFBundleGetMainBundle());
  BOOL same = its && CFEqual(url, its);
  if (its) {
    CFRelease(its);
  }
  return same;
}

static Boolean CopyProperty(CFURLRef url, CFStringRef key, void *value, CFErrorRef *error) {
  if (AsksAboutItself(url, key)) {
    *(CFTypeRef *)value = CFRetain(kCFBooleanFalse);
    return true;
  }
  return CFURLCopyResourcePropertyForKey(url, key, value, error);
}
SR_INTERPOSE(CopyProperty, CFURLCopyResourcePropertyForKey)

void SRMacKnowItself(void) {
  SEL selector = @selector(getResourceValue:forKey:error:);
  Method method = class_getInstanceMethod(NSURL.class, selector);
  BOOL (*original)(NSURL *, SEL, id *, NSString *, NSError **) = (void *)method_getImplementation(method);
  method_setImplementation(method, imp_implementationWithBlock(^BOOL(NSURL *url, id *value, NSString *key, NSError **error) {
    if (AsksAboutItself((__bridge CFURLRef)url, (__bridge CFStringRef)key)) {
      *value = @NO;
      return YES;
    }
    return original(url, selector, value, key, error);
  }));
}
