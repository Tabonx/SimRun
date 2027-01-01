// userdrag <drags>: drags a window of its own as a user does, with the real pointer, and fails if the window doesn't follow to the end
// (tests/checks/mac-user-drag.sh). 77: macOS doesn't let this program press the mouse.
// userdrag release: lets the button go once its input ends, so that it isn't held down for good if the other is killed.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <spawn.h>

extern char **environ;

static void Post(CGEventType type, CGPoint p) {
  CGEventRef event = CGEventCreateMouseEvent(NULL, type, p, kCGMouseButtonLeft);
  CGEventPost(kCGHIDEventTap, event);
  CFRelease(event);
}
static int Release(void) {
  char c;
  while (read(0, &c, 1) > 0) {
  }
  if (CGEventSourceButtonState(kCGEventSourceStateHIDSystemState, kCGMouseButtonLeft)) {
    CGEventRef now = CGEventCreate(NULL);
    Post(kCGEventLeftMouseUp, CGEventGetLocation(now));
    CFRelease(now);
    usleep(200000);   // it is on its way
  }
  return 0;
}
static void StartRelease(char *self) {
  int ends[2];
  pipe(ends);
  fcntl(ends[1], F_SETFD, FD_CLOEXEC);
  posix_spawn_file_actions_t files;
  posix_spawn_file_actions_init(&files);
  posix_spawn_file_actions_adddup2(&files, ends[0], 0);
  posix_spawnattr_t apart;
  posix_spawnattr_init(&apart);
  posix_spawnattr_setflags(&apart, POSIX_SPAWN_SETSID);
  char *arguments[] = { self, "release", NULL };
  if (posix_spawn(NULL, self, &files, &apart, arguments, environ) != 0) {
    fprintf(stderr, "userdrag: nothing would let the button go\n");
    exit(1);
  }
  close(ends[0]);
}

static CGRect Frame(CGWindowID window) {
  CFArrayRef ids = CFArrayCreate(NULL, (const void *[]){ (void *)(uintptr_t)window }, 1, NULL);
  NSArray<NSDictionary *> *found = CFBridgingRelease(CGWindowListCreateDescriptionFromArray(ids));
  CFRelease(ids);
  CGRect frame = CGRectNull;
  CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)found.firstObject[(id)kCGWindowBounds], &frame);
  return frame;
}
// How far the window is from where the pointer took it.
static double Drag(CGWindowID window) {
  CGRect from = Frame(window);
  double way = from.origin.x > 400 ? -300 : 300;
  CGPoint grip = { CGRectGetMidX(from), from.origin.y + 12 }, p = grip;
  Post(kCGEventMouseMoved, p);
  usleep(50000);
  Post(kCGEventLeftMouseDown, p);
  usleep(50000);
  for (int i = 1; i <= 150; i++) {
    p.x = grip.x + way * i / 150;
    Post(kCGEventLeftMouseDragged, p);
    usleep(10000);
  }
  Post(kCGEventLeftMouseUp, p);
  usleep(300000);
  return fabs(Frame(window).origin.x - from.origin.x - way);
}

int main(int argc, char **argv) {
  if (argc != 2) {
    fprintf(stderr, "usage: userdrag <drags> | release\n");
    return 2;
  }
  if (!strcmp(argv[1], "release")) {
    return Release();
  }
  if (!CGPreflightPostEventAccess()) {
    return 77;
  }
  int drags = atoi(argv[1]);
  StartRelease(argv[0]);
  [NSApplication.sharedApplication setActivationPolicy:NSApplicationActivationPolicyRegular];
  NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(200, 400, 400, 200) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
  window.title = @"Dragged by a check of SkyRoom";
  window.level = NSFloatingWindowLevel;
  [window orderFrontRegardless];
  CGWindowID number = (CGWindowID)window.windowNumber;
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
    sleep(1);
    int stopped = 0;
    for (int i = 0; i < drags; i++) {
      double off = Drag(number);
      stopped += off > 20;
      printf("%s: %.0f points off\n", off > 20 ? "stopped" : "followed", off);
    }
    printf("%d of %d drags stopped\n", stopped, drags);
    exit(stopped != 0);
  });
  [NSApp run];
}
