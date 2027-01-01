// macwatch <bundle ID> <file> [<pid>]: what a user could notice of an app and the services macOS runs for it, looked at all the time until SIGTERM (tests/checks/mac*.sh).
// The process with the pid is an app that only the watched one could bring to the front.
// The file begins with "watching <key>", the key of a shortcut that no app has for itself. Each line after it is something noticed; the last
// one tells how often it looked: "samples=<n> gap=<ms>".
#import <AppKit/AppKit.h>
#include <Carbon/Carbon.h>
#import <dlfcn.h>
#include <sys/file.h>

extern pid_t responsibility_get_pid_responsible_for_pid(pid_t pid);

static volatile sig_atomic_t gStop;
static void Stop(int signal) {
  gStop = 1;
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
  if (argc < 3) {
    fprintf(stderr, "usage: macwatch <bundle ID> <file> [<pid>]\n");
    return 2;
  }
  signal(SIGTERM, Stop);
  FILE *out = fopen(argv[2], "w");
  setvbuf(out, NULL, _IOLBF, 0);
  NSString *app = @(argv[1]);
  pid_t bystander = argc > 3 ? atoi(argv[3]) : -1;
  CFTypeRef (*asnOf)(CFAllocatorRef, pid_t) = dlsym(RTLD_DEFAULT, "_LSASNCreateWithPid");
  CFTypeRef (*about)(int, CFTypeRef, CFStringRef) = dlsym(RTLD_DEFAULT, "_LSCopyApplicationInformationItem");
  CFTypeRef (*front)(int) = dlsym(RTLD_DEFAULT, "_LSCopyFrontApplication");
  void *skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
  int (*keyboard)(ProcessSerialNumber *, bool *) = dlsym(skyLight, "SLPSGetKeyFocusProcess");
  int connection = ((int (*)(void))dlsym(skyLight, "SLSMainConnectionID"))();
  CFArrayRef (*spacesOf)(int, int, CFArrayRef) = dlsym(skyLight, "SLSCopySpacesForWindows");   // only spaces of displays
  OSStatus (*pidOf)(const ProcessSerialNumber *, pid_t *) = dlsym(RTLD_DEFAULT, "GetProcessPID");
  NSInteger pasteboard = NSPasteboard.generalPasteboard.changeCount;
  NSMutableSet<NSNumber *> *before = nil;   // questions of macOS that were there already
  NSMutableDictionary<NSNumber *, NSNumber *> *ours = [NSMutableDictionary dictionary];
  NSMutableSet *told = [NSMutableSet set];
  void (^tell)(NSString *) = ^(NSString *what) {
    if (![told containsObject:what]) {
      [told addObject:what];
      fprintf(out, "%s\n", what.UTF8String);
    }
  };
  // each app on the Mac hears it, and none learns who said it: so one that only the watched app sends
  [NSDistributedNotificationCenter.defaultCenter addObserverForName:[app stringByAppendingString:@".said"] object:nil queue:nil usingBlock:^(NSNotification *n) {
    tell([NSString stringWithFormat:@"other apps hear from it: %@", n.object]);
  }];
  int samples = 0, windows = 0;
  CFAbsoluteTime last = CFAbsoluteTimeGetCurrent(), gap = 0;
  UInt32 key = FreeKey();
  fprintf(out, "watching %u\n", key);
  while (!gStop) {
    @autoreleasepool {
      int count = 0;
      NSMutableSet<NSNumber *> *questions = [NSMutableSet set];
      for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionAll, 0))) {
        NSNumber *pid = w[(id)kCGWindowOwnerPID];
        CFTypeRef asn = NULL;
        if (!ours[pid]) {
          ours[pid] = @NO;
          for (NSNumber *process in @[ pid, @(responsibility_get_pid_responsible_for_pid(pid.intValue)) ]) {
            CFTypeRef one = asnOf(NULL, process.intValue);
            id bundle = one ? CFBridgingRelease(about(-2, one, kCFBundleIdentifierKey)) : nil;
            if (one) {
              CFRelease(one);
            }
            if ([bundle isEqual:app]) {
              ours[pid] = @YES;
            }
          }
        }
        BOOL onScreen = [w[(id)kCGWindowIsOnscreen] boolValue];
        if (onScreen && [@[ @"UserNotificationCenter", @"CoreLocationAgent", @"Location Services" ] containsObject:w[(id)kCGWindowOwnerName] ?: @""]) {
          [questions addObject:w[(id)kCGWindowNumber]];
        }
        if (ours[pid].boolValue) {
          count++;
          NSString *window = [NSString stringWithFormat:@"window %@ of %@ (%@) layer %@ %@", w[(id)kCGWindowNumber], w[(id)kCGWindowOwnerName], pid, w[(id)kCGWindowLayer], w[(id)kCGWindowBounds]];
          if (onScreen) {
            tell([@"visible " stringByAppendingString:window]);
          }
          // one on another space than the user's, or behind their full screen app, would show up later
          if ([CFBridgingRelease(spacesOf(connection, 7, (__bridge CFArrayRef)@[ w[(id)kCGWindowNumber] ])) count]) {
            tell([@"on a space of a display: " stringByAppendingString:window]);
          }
          asn = asn ?: asnOf(NULL, pid.intValue);
          id type = asn ? CFBridgingRelease(about(-2, asn, CFSTR("ApplicationType"))) : nil;
          if ([type isEqual:@"Foreground"]) {
            tell(@"in the Dock");
          }
        }
        if (asn) {
          CFRelease(asn);
        }
      }
      windows = MAX(windows, count);
      before = before ?: [questions copy];
      if (![questions isSubsetOfSet:before]) {
        tell(@"macOS asks the user something");
      }
      CFTypeRef first = front(-2);
      if (first) {
        if ([CFBridgingRelease(about(-2, first, kCFBundleIdentifierKey)) isEqual:app]) {
          tell(@"in front");
        }
        CFRelease(first);
      }
      ProcessSerialNumber typing = { 0 };
      bool stolen = NO;
      pid_t typist = 0;
      if (keyboard(&typing, &stolen) == 0 && pidOf(&typing, &typist) == 0 && (typist == bystander || ours[@(typist)].boolValue)) {
        tell(typist == bystander ? @"it gives another app what the user types" : @"it gets what the user types");
      }
      if (NSPasteboard.generalPasteboard.changeCount != pasteboard) {   // the user may copy something meanwhile
        pasteboard = NSPasteboard.generalPasteboard.changeCount;
        NSArray *types = NSPasteboard.generalPasteboard.types;
        if (!types.count || [types containsObject:app]) {
          tell(@"the user's pasteboard changed");
        }
      }
      if (samples % 50 == 0 && IsTaken(key)) {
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
