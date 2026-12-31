// macwatch <bundle ID> <file>: what a user could notice of an app and the services macOS runs for it, looked at all the time until SIGTERM (tests/checks/mac*.sh).
// Each line of the file is something noticed; the last one tells how often it looked: "samples=<n> gap=<ms>".
#import <AppKit/AppKit.h>
#include <Carbon/Carbon.h>
#import <dlfcn.h>

extern pid_t responsibility_get_pid_responsible_for_pid(pid_t pid);

static volatile sig_atomic_t gStop;
static void Stop(int signal) {
  gStop = 1;
}
int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: macwatch <bundle ID> <file>\n");
    return 2;
  }
  signal(SIGTERM, Stop);
  FILE *out = fopen(argv[2], "w");
  setvbuf(out, NULL, _IOLBF, 0);
  NSString *app = @(argv[1]);
  CFTypeRef (*asnOf)(CFAllocatorRef, pid_t) = dlsym(RTLD_DEFAULT, "_LSASNCreateWithPid");
  CFTypeRef (*about)(int, CFTypeRef, CFStringRef) = dlsym(RTLD_DEFAULT, "_LSCopyApplicationInformationItem");
  CFTypeRef (*front)(int) = dlsym(RTLD_DEFAULT, "_LSCopyFrontApplication");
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
  int samples = 0, windows = 0;
  CFAbsoluteTime last = CFAbsoluteTimeGetCurrent(), gap = 0;
  fprintf(out, "watching\n");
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
          if (onScreen) {
            tell([NSString stringWithFormat:@"visible window %@ of %@ layer %@ %@", w[(id)kCGWindowNumber], w[(id)kCGWindowOwnerName], w[(id)kCGWindowLayer], w[(id)kCGWindowBounds]]);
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
      if (NSPasteboard.generalPasteboard.changeCount != pasteboard) {   // the user may copy something meanwhile
        pasteboard = NSPasteboard.generalPasteboard.changeCount;
        NSArray *types = NSPasteboard.generalPasteboard.types;
        if (!types.count || [types containsObject:app]) {
          tell(@"the user's pasteboard changed");
        }
      }
      // one of Probe.shortcut's, which nobody can register while another has it
      EventHotKeyRef shortcut = NULL;
      if (samples % 50 == 0 && RegisterEventHotKey(kVK_F19, controlKey | optionKey | shiftKey | cmdKey, (EventHotKeyID){ 1, 1 }, GetApplicationEventTarget(),
                                                   kEventHotKeyExclusive, &shortcut) == eventHotKeyExistsErr) {
        tell(@"a shortcut is taken");
      }
      if (shortcut) {
        UnregisterEventHotKey(shortcut);
      }
      CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
      gap = MAX(gap, now - last);
      last = now;
      samples++;
      usleep(2000);
    }
  }
  fprintf(out, "samples=%d gap=%.0fms windows=%d\n", samples, gap * 1000, windows);
  return 0;
}
