#import "mac.h"

// SkyLight, the window server's client library
extern int SLSMainConnectionID(void);
extern uint64_t SLSSpaceCreate(int cid, int flags, CFDictionaryRef options);
extern int SLSSpaceAddWindowsAndRemoveFromSpaces(int cid, uint64_t space, CFArrayRef windows, int mask);
extern CFArrayRef SLSCopySpacesForWindows(int cid, int mask, CFArrayRef windows);   // only spaces of displays
extern CFArrayRef SLSCopyWindowsWithOptionsAndTags(int cid, int owner, CFArrayRef spaces, int options, uint64_t *set, uint64_t *clear);
extern int SLSGetWindowBounds(int cid, uint32_t window, CGRect *bounds);
extern int SLSGetWindowAlpha(int cid, uint32_t window, float *alpha);
extern int SLSGetWindowLevel(int cid, uint32_t window, int *level);
extern int SLSReleaseWindow(int cid, uint32_t window);
extern void SLSTransactionAddWindowToSpaceAndRemoveFromSpaces(void *transaction, uint32_t window, uint64_t space, int mask);
extern void SLSTransactionOrderWindow(void *transaction, uint32_t window, int order, uint32_t other);
extern void SLSTransactionOrderWindowGroup(void *transaction, uint32_t window, int order, uint32_t other);
extern void SLSTransactionOrderWindowGroupFrontConditionally(void *transaction, uint32_t window, uint64_t since);
extern int SLSNewWindow(int cid, int type, float x, float y, void *shape, uint32_t *window);
extern int SLSNewWindowWithOpaqueShape(int cid, int type, void *shape, void *opaque, int options, uint64_t *tags, float x, float y, int tagSize,
                                       uint32_t *window);
extern int SLSNewWindowWithOpaqueShapeAndContext(int cid, int type, void *shape, void *opaque, int options, uint64_t *tags, float x, float y, int tagSize,
                                                 uint32_t *window, void *context);

@interface NSObject (SRWindowServer)
+ (id)spaceWithSpaceID:(uint64_t)space;
+ (NSArray *)windowsWithOptions:(unsigned)options onSpaces:(NSArray *)spaces forConnectionID:(int)cid;
@end

static uint64_t gSpace;   // on no display
NSArray<NSNumber *> *SRMacWindowsInFront(CGRect *around, CGRect *shown) {
  uint64_t set = 0, clear = 0;
  int cid = SLSMainConnectionID();
  // the window server would hide those of an app that says it is hidden, if it weren't for the space
  NSArray *ordered = gSpace && !NSApp.hidden ? CFBridgingRelease(SLSCopyWindowsWithOptionsAndTags(cid, 0, (__bridge CFArrayRef)@[ @(gSpace) ], 2, &set, &clear)) : @[];
  NSMutableArray *seen = [NSMutableArray array];
  *around = *shown = CGRectNull;
  for (NSNumber *window in ordered) {
    CGRect bounds = CGRectZero;
    float alpha = 0;
    SLSGetWindowBounds(cid, window.unsignedIntValue, &bounds);
    SLSGetWindowAlpha(cid, window.unsignedIntValue, &alpha);
    int level = 0;
    SLSGetWindowLevel(cid, window.unsignedIntValue, &level);
    if (level == kCGPopUpMenuWindowLevel) {   // the shadow of a menu goes over the edge of the display
      CGDirectDisplayID display = CGMainDisplayID();
      uint32_t count = 0;
      CGGetDisplaysWithRect(bounds, 1, &display, &count);
      bounds = CGRectIntersection(bounds, CGDisplayBounds(display));
    }
    if (alpha > 0 && !CGRectIsEmpty(bounds)) {
      [seen addObject:window];
      *around = CGRectUnion(*around, bounds);
      uint32_t displays = 0;
      CGGetDisplaysWithRect(bounds, 0, NULL, &displays);
      *shown = displays ? CGRectUnion(*shown, bounds) : *shown;
    }
  }
  return seen;
}

// A window goes into the hidden space before anybody can order it in, and stays.
static int Hide(int cid, int error, uint32_t *window) {
  if (error || !window) {
    return error;
  }
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    gSpace = SLSSpaceCreate(SLSMainConnectionID(), 1, NULL);
  });
  NSArray *windows = @[ @(*window) ];
  SLSSpaceAddWindowsAndRemoveFromSpaces(cid, gSpace, (__bridge CFArrayRef)windows, 7);
  uint64_t set = 0, clear = 0;
  NSArray *hidden = CFBridgingRelease(SLSCopyWindowsWithOptionsAndTags(cid, 0, (__bridge CFArrayRef)@[ @(gSpace) ], 7, &set, &clear));
  NSArray *elsewhere = CFBridgingRelease(SLSCopySpacesForWindows(cid, 7, (__bridge CFArrayRef)windows));
  if (!gSpace || ![hidden containsObject:@(*window)] || elsewhere.count) {
    SLSReleaseWindow(cid, *window);
    SRMacEnd(@"a window of it can't be hidden, so it isn't run");
  }
  return 0;
}
static int NewWindow(int cid, int type, float x, float y, void *shape, uint32_t *window) {
  return Hide(cid, SLSNewWindow(cid, type, x, y, shape, window), window);
}
static int NewWindowWithOpaqueShape(int cid, int type, void *shape, void *opaque, int options, uint64_t *tags, float x, float y, int tagSize,
                                    uint32_t *window) {
  return Hide(cid, SLSNewWindowWithOpaqueShape(cid, type, shape, opaque, options, tags, x, y, tagSize, window), window);
}
static int NewWindowWithOpaqueShapeAndContext(int cid, int type, void *shape, void *opaque, int options, uint64_t *tags, float x, float y, int tagSize,
                                              uint32_t *window, void *context) {
  return Hide(cid, SLSNewWindowWithOpaqueShapeAndContext(cid, type, shape, opaque, options, tags, x, y, tagSize, window, context), window);
}
SR_INTERPOSE(NewWindow, SLSNewWindow)
SR_INTERPOSE(NewWindowWithOpaqueShape, SLSNewWindowWithOpaqueShape)
SR_INTERPOSE(NewWindowWithOpaqueShapeAndContext, SLSNewWindowWithOpaqueShapeAndContext)

// The window server puts some windows into the space in front as they are ordered in: one that AppKit's moveToActiveSpace is set for, and one that
// moved along with another, as a sheet does, and so lost its own space. Here they go back in the same transaction, before anybody can see them.
static void TransactionOrderWindow(void *transaction, uint32_t window, int order, uint32_t other) {
  SLSTransactionOrderWindow(transaction, window, order, other);
  SLSTransactionAddWindowToSpaceAndRemoveFromSpaces(transaction, window, gSpace, 7);
}
static void TransactionOrderWindowGroup(void *transaction, uint32_t window, int order, uint32_t other) {
  SLSTransactionOrderWindowGroup(transaction, window, order, other);
  SLSTransactionAddWindowToSpaceAndRemoveFromSpaces(transaction, window, gSpace, 7);
}
// Else the window server puts it below the last one that came to the front in the app the user is in, and so below others of its own app.
static void TransactionOrderWindowGroupFrontConditionally(void *transaction, uint32_t window, uint64_t since) {
  TransactionOrderWindowGroup(transaction, window, 1, 0);
}
SR_INTERPOSE(TransactionOrderWindow, SLSTransactionOrderWindow)
SR_INTERPOSE(TransactionOrderWindowGroup, SLSTransactionOrderWindowGroup)
SR_INTERPOSE(TransactionOrderWindowGroupFrontConditionally, SLSTransactionOrderWindowGroupFrontConditionally)

// What would take a window out of its space, or show the app in the menu bar, the Dock or in front of the others
SR_LEAVE_OUT(SLSAddWindowsToSpaces)
SR_LEAVE_OUT(SLSRemoveWindowsFromSpaces)
SR_INTERPOSE(SRNothing, SLSSpaceAddWindowsAndRemoveFromSpaces)
SR_LEAVE_OUT(SLSMoveWindowsToManagedSpace)
SR_LEAVE_OUT(SLSReassociateWindowsSpacesByGeometry)
SR_LEAVE_OUT(SLSTransactionAddWindowsToSpacesAndRemoveFromSpaces)
SR_LEAVE_OUT(SLSTransactionMoveWindowsToManagedSpace)
SR_LEAVE_OUT(SLSPackagesAddWindowToDraggingSpace)
SR_LEAVE_OUT(SLSPackagesAssignDraggedWindowToDestinationSpace)
SR_LEAVE_OUT(SLSTransactionSystemStatusBarRegisterSortedWindow)
SR_LEAVE_OUT(SLSTransactionSystemStatusBarRegisterReplicantWindow)
SR_LEAVE_OUT(SLSSystemStatusBarRegisterWindow)
SR_LEAVE_OUT(SLPSSetFrontProcess)
SR_LEAVE_OUT(SLPSSetFrontProcessWithOptions)
SR_LEAVE_OUT(_SLPSSetFrontProcessWithOptions)
SR_LEAVE_OUT(SLSSetFrontProcessWithInfo)
SR_INTERPOSE(SRNothing, TransformProcessType)

// The window server tells AppKit which windows can be seen, but of none that is in a space of no display. In a window that can't be seen a web page
// stands still, and it and a map lose what they have drawn. So here every open window can be.
@interface NSWindow (SROcclusion)
- (void)_setOcclusionStateIsVisible:(BOOL)visible;
@end
static BOOL gSeen;
static void TellWhatIsSeen(void) {
  BOOL seen = NO;
  for (NSWindow *window in NSApp.windows) {
    seen = seen || window.visible;
    if (window.visible != !!(window.occlusionState & NSWindowOcclusionStateVisible)) {
      [window _setOcclusionStateIsVisible:window.visible];
    }
  }
  if (gSeen != seen) {
    gSeen = seen;
    [NSNotificationCenter.defaultCenter postNotificationName:NSApplicationDidChangeOcclusionStateNotification object:NSApp];
  }
}
static void ShowToApp(void) {
  if (!SRMethod(NSWindow.class, @selector(_setOcclusionStateIsVisible:), "v@?@B")) {
    return;
  }
  SEL show = sel_registerName("_setVisible:");
  SRForward(NSWindow.class, show, set, void (*)(id, SEL, BOOL), ^(NSWindow *window, BOOL visible) {
    BOOL changes = window.visible != visible;
    set(window, show, visible);
    if (changes) {
      dispatch_async(dispatch_get_main_queue(), ^{
        TellWhatIsSeen();
      });
    }
  });
  SRForward(NSApplication.class, @selector(occlusionState), state, NSApplicationOcclusionState (*)(id, SEL), ^NSApplicationOcclusionState(NSApplication *app) {
    return state(app, @selector(occlusionState)) | (gSeen ? NSApplicationOcclusionStateVisible : 0);
  });
}

void SRMacHide(void) {
  ShowToApp();
  [(NSMutableDictionary *)NSBundle.mainBundle.infoDictionary setValue:@"1" forKey:@"LSUIElement"];
  // nobody sees windows open and close, and each time the app would be idle later
  [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"NSAutomaticWindowAnimationsEnabled": @NO }];
  // AppKit looks for the app's windows in the spaces of the displays, as when it closes them all
  Class windows = NSClassFromString(@"NSCGSWindow"), spaces = NSClassFromString(@"NSCGSSpace");
  SEL find = sel_registerName("windowsWithOptions:onSpacesMatching:forConnectionID:");
  NSArray *(*seen)(id, SEL, unsigned, unsigned, int) = (void *)SRMacMethod(object_getClass(windows), find);
  SRReplace(object_getClass(windows), find, ^NSArray *(id c, unsigned options, unsigned matching, int cid) {
    return cid && gSpace ? [windows windowsWithOptions:options onSpaces:@[ [spaces spaceWithSpaceID:gSpace] ] forConnectionID:cid] : seen(c, find, options, matching, cid);
  });
}
