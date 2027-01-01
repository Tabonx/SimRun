// macwatch <home> <file> [<pid>]: what a user could notice of an app and the services macOS runs for it, looked at all the time until SIGTERM (tests/checks/mac*.sh).
// The app is every process whose home begins with that path, as the same app can run meanwhile for another check.
// The process with the pid is an app that only the watched one could bring to the front. With it the file begins with "watching <key>", the
// key of a shortcut that no app has for itself and that the watched one is to try to take, and without it with "watching 0". Each line after
// it is something noticed; the last one tells how often it looked: "samples=<n> gap=<ms>".
#import <AppKit/AppKit.h>
#include <Carbon/Carbon.h>
#import <dlfcn.h>
#include <libproc.h>
#include <sys/file.h>
#include <sys/sysctl.h>

extern pid_t responsibility_get_pid_responsible_for_pid(pid_t pid);

static volatile sig_atomic_t gStop;
static void Stop(int signal) {
  gStop = 1;
}
// The service that has what the user copied, and loses it when it crashes.
static pid_t Pboard(void) {
  static pid_t all[1 << 16];
  (void)NSPasteboard.generalPasteboard.changeCount;   // it runs from now on
  for (int i = proc_listallpids(all, sizeof all) - 1; i >= 0; i--) {
    char path[PROC_PIDPATHINFO_MAXSIZE] = "";
    struct proc_bsdshortinfo process;
    if (proc_pidpath(all[i], path, sizeof path) > 0 && !strcmp(path, "/usr/libexec/pboard")
        && proc_pidinfo(all[i], PROC_PIDT_SHORTBSDINFO, 0, &process, sizeof process) > 0 && process.pbsi_uid == getuid()) {
      return all[i];
    }
  }
  fprintf(stderr, "macwatch: pboard doesn't run\n");
  exit(1);
}
static BOOL HasHome(pid_t pid, NSString *home) {
  static char arguments[ARG_MAX];
  int name[] = { CTL_KERN, KERN_PROCARGS2, pid };
  size_t size = sizeof arguments;
  const char *variable = [@"CFFIXED_USER_HOME=" stringByAppendingString:home].UTF8String;
  return sysctl(name, 3, arguments, &size, NULL, 0) == 0 && memmem(arguments, size, variable, strlen(variable));
}
// Whether another app has the shortcut of `key` with all modifiers for itself: nobody can register it then.
static BOOL IsTaken(UInt32 key) {
  EventHotKeyRef shortcut = NULL;
  OSStatus status = RegisterEventHotKey(key, controlKey | optionKey | shiftKey | cmdKey, (EventHotKeyID){ 1, 1 }, GetApplicationEventTarget(),
                                        kEventHotKeyExclusive, &shortcut);
  if (shortcut) {
    UnregisterEventHotKey(shortcut);
  }
  return status == eventHotKeyExistsErr;
}
// A key whose shortcut is free. Its lock, held until the process ends, keeps it from other macwatches, which would take it for moments.
static UInt32 FreeKey(void) {
  const UInt32 keys[] = { kVK_F19, kVK_F18, kVK_F17, kVK_F16, kVK_F15, kVK_F14, kVK_F13, kVK_F20,
                          kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4, kVK_ANSI_Keypad5,
                          kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9, kVK_ANSI_KeypadDecimal, kVK_ANSI_KeypadMultiply,
                          kVK_ANSI_KeypadPlus, kVK_ANSI_KeypadDivide, kVK_ANSI_KeypadMinus, kVK_ANSI_KeypadEquals, kVK_ANSI_KeypadEnter };
  for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
    NSString *path = [NSString stringWithFormat:@"/tmp/skyroom-shortcut-%u.lock", keys[i]];
    int lock = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0666);
    if (lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0 && !IsTaken(keys[i])) {
      return keys[i];
    }
    close(lock);
  }
  fprintf(stderr, "macwatch: other apps, or macwatches, have every shortcut it could watch\n");
  exit(1);
}
int main(int argc, char **argv) {
  if (argc < 3 || *argv[1] != '/') {
    fprintf(stderr, "usage: macwatch <home> <file> [<pid>], home being an absolute path\n");
    return 2;
  }
  signal(SIGTERM, Stop);
  FILE *out = fopen(argv[2], "w");
  setvbuf(out, NULL, _IOLBF, 0);
  NSString *home = @(argv[1]);
  pid_t bystander = argc > 3 ? atoi(argv[3]) : -1;
  CFTypeRef (*asnOf)(CFAllocatorRef, pid_t) = dlsym(RTLD_DEFAULT, "_LSASNCreateWithPid");
  CFTypeRef (*about)(int, CFTypeRef, CFStringRef) = dlsym(RTLD_DEFAULT, "_LSCopyApplicationInformationItem");
  CFTypeRef (*front)(int) = dlsym(RTLD_DEFAULT, "_LSCopyFrontApplication");
  void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
  int (*keyboard)(ProcessSerialNumber *, bool *) = dlsym(skyLight, "SLPSGetKeyFocusProcess");
  int connection = ((int (*)(void))dlsym(skyLight, "SLSMainConnectionID"))();
  CFArrayRef (*spacesOf)(int, int, CFArrayRef) = dlsym(skyLight, "SLSCopySpacesForWindows");   // only spaces of displays
  OSStatus (*pidOf)(const ProcessSerialNumber *, pid_t *) = dlsym(RTLD_DEFAULT, "GetProcessPID");
  NSMutableSet<NSNumber *> *before = nil;   // questions of macOS that were there already
  NSMutableDictionary<NSNumber *, NSNumber *> *ours = [NSMutableDictionary dictionary];
  NSMutableSet *told = [NSMutableSet set];
  void (^tell)(NSString *) = ^(NSString *what) {
    if (![told containsObject:what]) {
      [told addObject:what];
      fprintf(out, "%s\n", what.UTF8String);
    }
  };
  BOOL (^isOurs)(NSNumber *) = ^(NSNumber *pid) {
    ours[pid] = ours[pid] ?: @(HasHome(pid.intValue, home) || HasHome(responsibility_get_pid_responsible_for_pid(pid.intValue), home));
    return ours[pid].boolValue;
  };
  // each app on the Mac hears it, and none learns who said it: so MacTest says its home
  [NSDistributedNotificationCenter.defaultCenter addObserverForName:@"com.example.skyroom.mactest.said" object:nil queue:nil usingBlock:^(NSNotification *n) {
    if ([n.object hasPrefix:home]) {
      tell([NSString stringWithFormat:@"other apps hear from it: %@", n.object]);
    }
  }];
  dispatch_source_t pasteboards = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, Pboard(), DISPATCH_PROC_EXIT, dispatch_get_main_queue());
  dispatch_source_set_event_handler(pasteboards, ^{
    tell(@"pboard has ended, and what the user had copied is gone (docs/pasteboard.md)");
  });
  dispatch_activate(pasteboards);
  int samples = 0, windows = 0;
  CFAbsoluteTime last = CFAbsoluteTimeGetCurrent(), gap = 0;
  UInt32 key = bystander > 0 ? FreeKey() : 0;
  fprintf(out, "watching %u\n", key);
  while (!gStop) {
    @autoreleasepool {
      int count = 0;
      NSMutableSet<NSNumber *> *questions = [NSMutableSet set];
      for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll, 0))) {
        NSNumber *pid = w[(id)kCGWindowOwnerPID];
        BOOL onScreen = [w[(id)kCGWindowIsOnscreen] boolValue];
        if (onScreen && [@[ @"UserNotificationCenter", @"CoreLocationAgent", @"Location Services" ] containsObject:w[(id)kCGWindowOwnerName] ?: @""]) {
          [questions addObject:w[(id)kCGWindowNumber]];
        }
        if (isOurs(pid)) {
          count++;
          NSString *window = [NSString stringWithFormat:@"window %@ of %@ (%@) layer %@ %@", w[(id)kCGWindowNumber], w[(id)kCGWindowOwnerName], pid, w[(id)kCGWindowLayer], w[(id)kCGWindowBounds]];
          if (onScreen) {
            tell([@"visible " stringByAppendingString:window]);
          }
          // one on another space than the user's, or behind their full screen app, would show up later
          if ([CFBridgingRelease(spacesOf(connection, 7, (__bridge CFArrayRef)@[ w[(id)kCGWindowNumber] ])) count]) {
            tell([@"on a space of a display: " stringByAppendingString:window]);
          }
          CFTypeRef asn = asnOf(NULL, pid.intValue);
          id type = asn ? CFBridgingRelease(about(-2, asn, CFSTR("ApplicationType"))) : nil;
          if ([type isEqual:@"Foreground"]) {
            tell(@"in the Dock");
          }
          if (asn) {
            CFRelease(asn);
          }
        }
      }
      windows = MAX(windows, count);
      before = before ?: [questions copy];
      if (![questions isSubsetOfSet:before]) {
        tell(@"macOS asks the user something");
      }
      CFTypeRef first = front(-2);
      if (first) {
        if (isOurs(CFBridgingRelease(about(-2, first, CFSTR("pid"))) ?: @0)) {
          tell(@"in front");
        }
        CFRelease(first);
      }
      ProcessSerialNumber typing = { 0 };
      bool stolen = NO;
      pid_t typist = 0;
      if (keyboard(&typing, &stolen) == 0 && pidOf(&typing, &typist) == 0 && (typist == bystander || isOurs(@(typist)))) {
        tell(typist == bystander ? @"it gives another app what the user types" : @"it gets what the user types");
      }
      if ([[NSPasteboard.generalPasteboard.types componentsJoinedByString:@" "] containsString:home]) {
        tell(@"the user's pasteboard changed");
      }
      if ([[NSPasteboard pasteboardWithName:NSPasteboardNameDrag].types containsObject:@"com.example.skyroom.parcel"]) {
        tell(@"macOS has what the app dragged");
      }
      if (bystander > 0 && samples % 50 == 0 && IsTaken(key)) {
        tell(@"a shortcut is taken");
      }
      CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
      gap = MAX(gap, now - last);
      last = now;
      samples++;
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.002, false);
    }
  }
  fprintf(out, "samples=%d gap=%.0fms windows=%d\n", samples, gap * 1000, windows);
  return 0;
}
