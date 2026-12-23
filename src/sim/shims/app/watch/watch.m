// watch — app.dylib's stand-in for what Carousel and LaunchServices give a watchOS app at launch (watchOS Simulator
// processes only; see docs/watchos.md).
//
// A SwiftUI watch app's main (App.main -> runApp) calls WatchKit's WKApplicationExtensionMain, which then
// UIApplicationMain's SPApplication (PepperUICore's PUICApplication) with SPApplicationDelegate. WatchKit reads the app
// from LaunchServices all along the way: +[LSBundleRecord bundleRecordForCurrentProcess] must be an
// LSApplicationRecord whose watchKitApplicationType is 1, with the app's URL and bundle identifier. There is no lsd, so
// it is nil, and:
//   * WKApplicationExtensionMain aborts "Unexpected app type 0": interposed to go straight to WKApplicationMain, which
//     is what it does for a watch app
//   * -[SPApplicationDelegate application:_didFinishLaunchingWithOptions:] aborts "Unable to start application"
//     (-[SPExtensionConnection _setupApp]), and CarouselServices' session-type lookup reads the record's
//     WKBackgroundModes and entitlements: the current process's record is a fake LSApplicationRecord built from the
//     Info.plist (record.m)
// The scene Carousel would create is the scenes module's (its watchOS specification), and the Digital Crown is hid's.
//
// Env: WATCH_VERBOSE.
#import <Foundation/Foundation.h>
#import "app.h"

#define LOG(fmt, ...) fprintf(stderr, "[watch] " fmt "\n", ##__VA_ARGS__)
static int gVerbose;
#define VLOG(fmt, ...) \
  do { \
    if (gVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

// ---------------------------------------------------------------- WatchKit's main
// Weak: app.dylib is the same library in iOS apps, which have no WatchKit (an unresolved interposee is skipped).
extern int WKApplicationExtensionMain(int argc, char **argv, NSString *delegateClassName) __attribute__((weak_import));
extern int WKApplicationMain(int argc, char **argv, NSString *delegateClassName) __attribute__((weak_import));
static int my_WKApplicationExtensionMain(int argc, char **argv, NSString *delegateClassName) {
  if (!SRModuleOn(SRModuleWatch) || !SRIsWatch() || !WKApplicationMain) {
    return WKApplicationExtensionMain(argc, argv, delegateClassName);
  }
  VLOG("WKApplicationExtensionMain(%s) -> WKApplicationMain", delegateClassName.UTF8String ?: "nil");
  return WKApplicationMain(argc, argv, delegateClassName);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  void *n, *o;
} interposers[] = {
  { (void *)my_WKApplicationExtensionMain, (void *)WKApplicationExtensionMain },
};

void SRWatchStart(void) {
  if (!SRIsWatch()) {
    return;
  }
  gVerbose = getenv("WATCH_VERBOSE") != NULL;
  if (!SRInstallApplicationRecord()) {
    LOG("no LSApplicationRecord: WatchKit can't start the app");
  }
}
