// drag.m — drag and drop inside the app (docs/macos.md). For an app on a Mac, CoreDrag follows the user's pointer, draws what is dragged and asks
// whatever app is under it. None of that starts here: the script's pointer goes over the app's own windows, and AppKit gets CoreDrag's messages.
#import "mac.h"

typedef OSStatus (*Track)(int message, uint32_t window, void *destination, void *drag);
typedef OSStatus (*Receive)(uint32_t window, void *destination, uint64_t message, void *drag);
typedef OSStatus (*Input)(CGEventRef event, uint32_t *modifiers, void *source, void *drag);
typedef void (*End)(void *drag, OSStatus status, void *context);
enum { kEntered = 2, kMoved, kLeft, kCompleted = 7 };   // messages of Track
enum { kPrepare, kPerform, kConclude };                 // of Receive
enum { kInsideThisApp = 1 << 1, kNotAccepted = -1857 };

extern OSStatus CoreDragInstallTrackingHandler(Track track, uint32_t window, void *destination, void **handler);
extern OSStatus CoreDragInstallReceiveMessageHandler(Receive receive, uint32_t window, void *destination, void **handler);
extern OSStatus CoreDragSetCGEventInputProc(void *drag, Input input, void *source);
extern OSStatus CoreDragGetAttributes(void *drag, uint32_t *attributes);
extern OSStatus CoreDragGetModifiers(void *drag, uint32_t *now, uint32_t *down, uint32_t *up);
extern OSStatus CoreDragGetMouseLocation(void *drag, CGPoint *mouse, CGPoint *pinned);
extern OSStatus CoreDragStartDragging(void);
extern OSStatus CoreDragStartDraggingAsync(void *drag, uint64_t modifiers, uint64_t options, End end, void *context);
extern int SLSInputModifierKeyState(int source, int key);

static Track gTrack, gComplete;   // AppKit's for its windows, and its own of no window, which hears of the end
static Receive gReceive;
static Input gInput;
static void *gSource;
static NSMapTable<NSNumber *, id> *gDestinations;   // what AppKit has for each window that takes drops, and for none
static OSStatus InstallTrack(Track track, uint32_t window, void *destination, void **handler) {
  *(window ? &gTrack : &gComplete) = track;
  gDestinations = gDestinations ?: [NSMapTable strongToWeakObjectsMapTable];
  [gDestinations setObject:(__bridge id)destination forKey:@(window)];
  return CoreDragInstallTrackingHandler(track, window, destination, handler);
}
static OSStatus InstallReceive(Receive receive, uint32_t window, void *destination, void **handler) {
  gReceive = receive;
  return CoreDragInstallReceiveMessageHandler(receive, window, destination, handler);
}
static OSStatus SetInput(void *drag, Input input, void *source) {
  gInput = input;
  gSource = source;
  return CoreDragSetCGEventInputProc(drag, input, source);
}
SR_INTERPOSE(InstallTrack, CoreDragInstallTrackingHandler)
SR_INTERPOSE(InstallReceive, CoreDragInstallReceiveMessageHandler)
SR_INTERPOSE(SetInput, CoreDragSetCGEventInputProc)

static void *gDrag;
static End gEnd;
static void *gContext;
static uint32_t gOver;     // the window that the pointer is over
static CGPoint gPlace;     // where it is for the drag, which a click in an alert of the drop no longer moves
static BOOL gHasButton;    // the app gets nothing of it until it is up
static int gQueued;
static __weak NSWindow *gModal;   // as the drag began
static BOOL gAsked;               // an alert or a menu that the drop has opened, and a script went on to answer it

// ---------------------------------------------------------------- what AppKit asks CoreDrag
static CGPoint Pointer(void) {
  NSPoint p = NSEvent.mouseLocation;
  return CGPointMake(p.x, NSMaxY(NSScreen.screens.firstObject.frame) - p.y);
}
static OSStatus MouseLocation(void *drag, CGPoint *mouse, CGPoint *pinned) {
  OSStatus status = CoreDragGetMouseLocation(drag, mouse, pinned);
  if (drag == gDrag && mouse) {
    *mouse = gPlace;
  }
  return status;
}
static OSStatus Attributes(void *drag, uint32_t *attributes) {
  OSStatus status = CoreDragGetAttributes(drag, attributes);
  if (drag == gDrag && !status) {
    *attributes |= kInsideThisApp;
  }
  return status;
}
static OSStatus Modifiers(void *drag, uint32_t *now, uint32_t *down, uint32_t *up) {   // any, and AppKit asks for each
  OSStatus status = CoreDragGetModifiers(drag, now, down, up);
  if (drag == gDrag && now) {
    *now = (uint32_t)NSEvent.modifierFlags;
  }
  return status;
}
static int IsHeld(int source, int key) {
  return (NSEvent.modifierFlags & NSEventModifierFlagCapsLock << key) != 0;
}
SR_INTERPOSE(MouseLocation, CoreDragGetMouseLocation)
SR_INTERPOSE(Attributes, CoreDragGetAttributes)
SR_INTERPOSE(Modifiers, CoreDragGetModifiers)
SR_INTERPOSE(IsHeld, SLSInputModifierKeyState)

// ---------------------------------------------------------------- what CoreDrag tells AppKit
static void Later(dispatch_block_t what) {
  gQueued++;
  CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
    if (gDrag) {
      what();
    }
    gQueued--;
  });
  CFRunLoopWakeUp(CFRunLoopGetMain());
}
static void *Destination(uint32_t window) {
  return (__bridge void *)[gDestinations objectForKey:@(window)];
}
static void Tell(int message) {
  if (gOver && Destination(gOver)) {
    gTrack(message, gOver, Destination(gOver), gDrag);
  }
}
static BOOL Takes(uint64_t message) {
  return gOver && Destination(gOver) && gReceive(gOver, Destination(gOver), message, gDrag) == noErr;
}
static void Finish(OSStatus status) {
  gOver = 0;
  gComplete(kCompleted, 0, Destination(0), gDrag);
  gEnd(gDrag, status, gContext);
  gDrag = NULL;
}

BOOL SRMacDragHasButton(void) {
  return gHasButton;
}
BOOL SRMacDragIsWaiting(void) {
  BOOL asks = gQueued && (NSApp.modalWindow != gModal || SRMacOpenMenu());
  gAsked = gAsked || asks;
  return gQueued && !asks;
}
void SRMacDragOver(void) {
  uint32_t number = (uint32_t)SRMacWindowUnderPointer().windowNumber;
  CGPoint place = Pointer();
  Later(^{
    gPlace = place;
    CGEventRef move = CGEventCreateMouseEvent(NULL, kCGEventLeftMouseDragged, place, kCGMouseButtonLeft);
    uint32_t modifiers = 0;
    gInput(move, &modifiers, gSource, gDrag);
    CFRelease(move);
    if (number != gOver) {
      Tell(kLeft);
      gOver = number;
      Tell(kEntered);
    }
    Tell(kMoved);
  });
}
void SRMacDrop(BOOL moved) {
  gHasButton = NO;
  Later(^{
    BOOL outside = !gOver, taken = Takes(kPrepare) && Takes(kPerform);
    if (taken) {
      Takes(kConclude);
    } else if (moved && outside) {
      SRMacRefused(@"the app dragged something out of its windows, where it can't drop it in SkyRoom");
    } else if (moved && !gAsked) {
      SRMacNothingCame(@"nothing there takes what is dropped");
    }
    Finish(taken ? noErr : kNotAccepted);
  });
}
void SRMacCancelDrag(void) {
  if (gHasButton) {
    Later(^{
      Tell(kLeft);
      Finish(userCanceledErr);
    });
  }
}

static NSString *const kNoDrag = @"the app asked for drag and drop in a way that it doesn't get in SkyRoom";
static OSStatus Start(void) {
  SRMacRefuseDrag(kNoDrag);
  return userCanceledErr;
}
static OSStatus StartAsync(void *drag, uint64_t modifiers, uint64_t options, End end, void *context) {
  if (SRMacIsPressed() && !gDrag && gTrack && gComplete && gReceive && gInput) {
    gDrag = drag;
    gPlace = Pointer();
    gEnd = end;
    gContext = context;
    gHasButton = YES;
    gModal = NSApp.modalWindow;
    gAsked = NO;
    SRMacDragOver();
  } else {
    SRMacRefuseDrag(kNoDrag);
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      end(drag, userCanceledErr, context);
    });
  }
  return noErr;
}
SR_INTERPOSE(Start, CoreDragStartDragging)
SR_INTERPOSE(StartAsync, CoreDragStartDraggingAsync)
