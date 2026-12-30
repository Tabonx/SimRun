// probe.dylib: a launch timeline, the same in SkyRoom (`skyroom run --insert`) and in the Simulator
// (SIMCTL_CHILD_DYLD_INSERT_LIBRARIES). Each line of the file LAUNCH_PROBE names is an event as JSON: when, in seconds
// since 1970, the CPU time of the process and of its main thread so far, page-ins, and for "layers" how many layers
// its windows have. bench.py reads them.
#import <UIKit/UIKit.h>
#include <mach/mach.h>
#include <sys/resource.h>
#include <sys/sysctl.h>
#include <sys/time.h>

extern int UIApplicationMain(int, char **, NSString *, NSString *);
static FILE *gOut;
static thread_t gMain;

static double Now(void) {
  struct timeval t;
  gettimeofday(&t, NULL);
  return t.tv_sec + t.tv_usec / 1e6;
}
static double Seconds(struct timeval t) {
  return t.tv_sec + t.tv_usec / 1e6;
}

static void Mark(const char *event, double when, int layers) {
  struct rusage u;
  getrusage(RUSAGE_SELF, &u);
  thread_basic_info_data_t i = { 0 };
  mach_msg_type_number_t n = THREAD_BASIC_INFO_COUNT;
  thread_info(gMain, THREAD_BASIC_INFO, (thread_info_t)&i, &n);
  double main = i.user_time.seconds + i.system_time.seconds + (i.user_time.microseconds + i.system_time.microseconds) / 1e6;
  fprintf(gOut, "{\"event\":\"%s\",\"t\":%.6f,\"cpu\":%.4f,\"main\":%.4f,\"pageins\":%ld,\"faults\":%ld,\"layers\":%d}\n", event, when,
          Seconds(u.ru_utime) + Seconds(u.ru_stime), main, u.ru_majflt, u.ru_minflt, layers);
  fflush(gOut);
}

static int CountLayers(CALayer *l) {
  int n = 1;
  for (CALayer *s in l.sublayers) {
    n += CountLayers(s);
  }
  return n;
}
static void WatchLayers(void) {
  static int last;
  int n = 0;
  for (UIWindowScene *s in UIApplication.sharedApplication.connectedScenes) {
    for (UIWindow *w in [s isKindOfClass:UIWindowScene.class] ? s.windows : @[]) {
      n += CountLayers(w.layer);
    }
  }
  if (n != last) {
    last = n;
    Mark("layers", Now(), n);
  }
}

static int ProbeMain(int argc, char **argv, NSString *principal, NSString *delegate) {
  Mark("UIApplicationMain", Now(), 0);
  CFRunLoopObserverRef o = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopBeforeWaiting, true, INT_MAX, ^(CFRunLoopObserverRef o, CFRunLoopActivity a) {
    WatchLayers();   // after Core Animation's own observer: committed
  });
  CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
  return UIApplicationMain(argc, argv, principal, delegate);
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *n, *o;
} interposers[] = { { (const void *)ProbeMain, (const void *)UIApplicationMain } };

__attribute__((constructor)) static void ProbeStart(void) {
  const char *path = getenv("LAUNCH_PROBE");
  gOut = path ? fopen(path, "w") : NULL;
  if (!gOut) {
    gOut = stderr;
  }
  gMain = mach_thread_self();
  struct kinfo_proc p;
  size_t n = sizeof p;
  int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
  if (!sysctl(mib, 4, &p, &n, NULL, 0)) {
    Mark("exec", Seconds(p.kp_proc.p_starttime), 0);
  }
  Mark("libraries", Now(), 0);
  NSDictionary<NSString *, NSString *> *names = @{
    UIApplicationDidFinishLaunchingNotification: @"didFinishLaunching", UISceneWillConnectNotification: @"sceneWillConnect",
    UISceneDidActivateNotification: @"sceneDidActivate",
  };
  for (NSString *name in names) {
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
      Mark(names[name].UTF8String, Now(), 0);
    }];
  }
}
