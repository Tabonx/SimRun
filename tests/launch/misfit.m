// misfit.dylib, misfit-mac.dylib: what SkyRoom's own libraries do on a system that has lost one method and changed another
// (tests/checks/misfits.sh).
#import "hook.h"

__attribute__((constructor)) static void Start(void) {
  SRReplace(NSObject.class, NSSelectorFromString(@"goneFromThisSystem"), ^(id own) {});
  SRReplace(NSObject.class, @selector(performSelector:withObject:), ^(id own, SEL selector, double number) {});
  if (getenv("MISFIT_CRASH")) {
    dispatch_async(dispatch_get_main_queue(), ^{
      abort();
    });
  }
}
