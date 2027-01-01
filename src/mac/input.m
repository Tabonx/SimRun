// input.m — the mouse and the keyboard of a script (native.ui). Their events are posted to the app's own queue: the window server, the
// pointer of the user and other apps hear nothing of them.
#import "mac.h"
#include "script/platform.h"
#include "script/script.h"
#include <Carbon/Carbon.h>
#include <dlfcn.h>

@interface NSWindow (SRFrameView)
- (NSView *)_borderView;
@end
@interface NSObject (SRTrackingAreas)
- (NSInteger)_structuralRegionID;
@end

static NSPoint gPointer = { -10000, -10000 };   // on the screen; on none before the first click
static NSEventModifierFlags gHeld;              // the keys that are
static NSEventType gPressed;                    // the button that is, by the event that did it
static NSUInteger gClicks;
static NSTimeInterval gReleased;
static NSInteger gNumber;
static __weak NSWindow *gUnder;                 // the window in which it went down
static NSPoint gStart;                          // where
static int gSent = 2, gUntaken, gUndragged;     // of its going down, its drags and its going up, all and what no view took, and the drags among that
static BOOL gRecognized;                        // the app has a gesture recognizer there, which takes nothing from the views

static NSString *gNothing;
static NSString *gKey;   // what nothing took, if gNothing is this
static NSString *gRefused;
void SRMacNothingCame(NSString *why) {
  gNothing = why;
}
void SRMacRefused(NSString *why) {
  gNothing = gRefused = why;
}
static BOOL gDrags;   // the mouse has moved since a button went down
void SRMacRefuseDrag(NSString *why) {
  if (gDrags) {
    SRMacRefused(why);
  }
}

void SRMacEndEvent(void) {
  [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0]
           atStart:NO];
}
void SRMacNothingTook(NSEvent *key) {
  if ([NSApp.keyWindow.firstResponder isKindOfClass:NSClassFromString(@"WKWebView")]) {   // WebKit doesn't tell whether the page listens to it
    return;
  }
  gNothing = gKey = SRMacShortcut(key.charactersIgnoringModifiers, key.modifierFlags);
}

static void Asked(NSResponder *last, SEL action) {   // it goes from one responder to the next
  BOOL performs = action != @selector(insertText:) && [last respondsToSelector:action];
  if (NSApp.currentEvent.type == NSEventTypeKeyDown && (action == sel_registerName("noop:") || (!last.nextResponder && !performs))) {
    SRMacNothingTook(NSApp.currentEvent);
  }
}

static NSWindow *WindowBelow(NSInteger number, NSPoint point);
// The user's pointer, buttons and modifier keys are none of the app's business: it runs beside what they do.
void SRMacTakeInput(void) {
  Class event = object_getClass(NSEvent.class);
  SRReplace(event, @selector(mouseLocation), ^NSPoint(Class c) {
    return gPointer;
  });
  SRReplace(event, @selector(modifierFlags), ^NSEventModifierFlags(Class c) {
    return gHeld;
  });
  SRReplace(event, @selector(pressedMouseButtons), ^NSUInteger(Class c) {
    if (SRMacOpenMenu()) {   // AppKit asks some time after the click whether to close it at the release, and an app can be that slow
      return 0;
    }
    return gPressed == NSEventTypeLeftMouseDown ? 1 : gPressed == NSEventTypeRightMouseDown ? 2 : 0;
  });
  SRReplace(object_getClass(NSWindow.class), @selector(windowNumberAtPoint:belowWindowWithWindowNumber:), ^NSInteger(Class c, NSPoint point, NSInteger number) {
    return WindowBelow(number, point).windowNumber;
  });
  SRReplace(NSWindow.class, @selector(mouseLocationOutsideOfEventStream), ^NSPoint(NSWindow *w) {
    return [w convertPointFromScreen:gPointer];
  });
  SRReplace(NSResponder.class, @selector(noResponderFor:), ^(NSResponder *last, SEL action) {   // where the user would hear a beep
    if (action == @selector(keyDown:)) {
      SRMacNothingTook(NSApp.currentEvent);
    }
    gUntaken += action == @selector(mouseDown:) || action == @selector(mouseDragged:) || action == @selector(mouseUp:) || action == @selector(rightMouseDown:) || action == @selector(rightMouseUp:);
    gUndragged += action == @selector(mouseDragged:);
    if (action == @selector(scrollWheel:)) {
      gNothing = @"nothing in the app scrolls there";
    }
  });
  // What makes text of its keys keeps to itself that it has nothing for one: it asks for noop:, or for a command or text that nobody takes.
  SEL command = @selector(doCommandBySelector:), insert = @selector(insertText:);
  SRForward(NSResponder.class, command, forward, void (*)(id, SEL, SEL), ^(NSResponder *first, SEL action) {
    Asked(first, action);
    forward(first, command, action);
  });
  SRForward(NSResponder.class, insert, pass, void (*)(id, SEL, id), ^(NSResponder *first, id text) {
    Asked(first, insert);
    pass(first, insert, text);
  });
  // A text view with Command held asks for nothing. One that can't be edited drops what it is asked.
  SEL keyDown = @selector(keyDown:), type = @selector(insertText:replacementRange:);
  SRForward(NSTextView.class, keyDown, take, void (*)(id, SEL, NSEvent *), ^(NSTextView *view, NSEvent *key) {
    if (key.modifierFlags & NSEventModifierFlagCommand) {
      SRMacNothingTook(key);
    }
    take(view, keyDown, key);
  });
  SRForward(NSTextView.class, command, perform, void (*)(id, SEL, SEL), ^(NSTextView *view, SEL action) {
    gNothing = nil;
    if (action == sel_registerName("noop:") || (!view.editable && (action == @selector(insertNewline:) || action == @selector(complete:)))) {
      SRMacNothingTook(NSApp.currentEvent);
    }
    perform(view, command, action);
  });
  SRForward(NSTextView.class, type, put, void (*)(id, SEL, id, NSRange), ^(NSTextView *view, id text, NSRange range) {
    if (!view.editable && NSApp.currentEvent.type == NSEventTypeKeyDown) {
      SRMacNothingTook(NSApp.currentEvent);
    }
    put(view, type, text, range);
  });
  // Text stays as the script has it. Without the service that looks for them, AppKit's quotes and dashes are the wrong characters.
  [NSUserDefaults.standardUserDefaults registerDefaults:@{
    @"NSAutomaticQuoteSubstitutionEnabled": @NO, @"NSAutomaticDashSubstitutionEnabled": @NO, @"NSAutomaticTextReplacementEnabled": @NO,
    @"NSAutomaticSpellingCorrectionEnabled": @NO, @"NSAutomaticCapitalizationEnabled": @NO, @"NSAutomaticPeriodSubstitutionEnabled": @NO }];
}

// ---------------------------------------------------------------- the mouse
extern void CGEventSetWindowLocation(CGEventRef event, CGPoint fromTopLeft);

CGPoint SRMacTurned(CGPoint p) {
  return CGPointMake(p.x, NSMaxY(NSScreen.screens.firstObject.frame) - p.y);
}
NSPoint SRMacOnScreen(CGPoint p) {
  CGPoint origin = SRMacBounds().origin;
  return SRMacTurned(CGPointMake(p.x + origin.x, p.y + origin.y));
}
CGRect SRMacFromScreen(NSRect r, CGPoint origin) {
  CGPoint p = SRMacTurned(CGPointMake(NSMinX(r), NSMaxY(r)));
  return CGRectMake(p.x - origin.x, p.y - origin.y, r.size.width, r.size.height);
}
static NSWindow *WindowBelow(NSInteger number, NSPoint point) {   // 0: the front one there
  for (NSWindow *window in SRMacWindows()) {
    if (!number && !window.ignoresMouseEvents && NSPointInRect(point, window.frame)) {
      return window;
    }
    number = window.windowNumber == number ? 0 : number;
  }
  return nil;
}
NSWindow *SRMacWindowAt(NSPoint point) {
  return WindowBelow(0, point);
}
static __weak NSWindow *gAimed;   // at this point, whatever is in front of it there
static NSPoint gAt;
void SRMacAimAt(NSWindow *window, CGPoint p) {
  gAimed = window;
  gAt = SRMacOnScreen(p);
}
NSView *SRMacViewAt(NSWindow *window, NSPoint point) {
  NSView *frame = window._borderView;
  return [frame hitTest:[frame.superview ?: frame convertPoint:[window convertPointFromScreen:point] fromView:nil]];
}

static void PointerIsAt(NSPoint point, BOOL down) {
  gPointer = point;
  SRScriptPointer(SRMacTurned(point), down);
}
static CGSize gMoved;   // to where the pointer is now
static void PostMouse(NSEventType type, BOOL down) {
  NSEvent *event = [NSEvent mouseEventWithType:type location:[gUnder convertPointFromScreen:gPointer] modifierFlags:gHeld timestamp:NSProcessInfo.processInfo.systemUptime
                                  windowNumber:gUnder.windowNumber context:nil eventNumber:gNumber clickCount:gClicks pressure:down];
  CGEventRef more = event.CGEvent;
  BOOL right = type == NSEventTypeRightMouseDown || type == NSEventTypeRightMouseUp || type == NSEventTypeRightMouseDragged;
  CGEventSetIntegerValueField(more, kCGMouseEventButtonNumber, right ? kCGMouseButtonRight : kCGMouseButtonLeft);   // AppKit gives it that of the left one
  CGEventSetIntegerValueField(more, kCGMouseEventDeltaX, gMoved.width);
  CGEventSetIntegerValueField(more, kCGMouseEventDeltaY, gMoved.height);
  gMoved = CGSizeZero;
  [NSApp postEvent:[NSEvent eventWithCGEvent:more] atStart:NO];
}
// The window server tells an app when the pointer comes into a window or leaves it. AppKit knows the tracking areas in it.
static id TrackingAreas(NSWindow *window) {   // nil: this macOS has them in another way
  id areas = window ? object_getIvar(window, class_getInstanceVariable(NSWindow.class, "_trackingAreaManager")) : nil;
  return [areas respondsToSelector:@selector(_structuralRegionID)] ? areas : nil;
}
static void Cross(NSWindow *window, NSEventType type) {
  if (TrackingAreas(window)) {
    [NSApp postEvent:[NSEvent enterExitEventWithType:type location:[window convertPointFromScreen:gPointer] modifierFlags:gHeld timestamp:NSProcessInfo.processInfo.systemUptime
                                        windowNumber:window.windowNumber context:nil eventNumber:0 trackingNumber:[TrackingAreas(window) _structuralRegionID] userData:NULL]
             atStart:NO];
  }
}
// A window is moved by the window server, which knows where it can be taken by. It tells the app nothing of the drag.
extern CFTypeRef SLSGetDragRegionLegacy(uint32_t window);
extern bool CGRegionContainsPoint(CFTypeRef region, CGPoint p);
extern int SLSPackagesDragWindowRelativeToMouse(int cid, uint32_t window, uint32_t options, double x, double y);
static __weak NSWindow *gDragged;
static NSPoint gGrip;   // where in it
static void DragBy(NSWindow *window, NSPoint point) {
  gDragged = window;
  gGrip = NSMakePoint(point.x - window.frame.origin.x, point.y - window.frame.origin.y);
}
static int DragWindow(int cid, uint32_t window, uint32_t options, double x, double y) {
  DragBy([NSApp windowWithWindowNumber:window], gPointer);
  return 0;
}
SR_INTERPOSE(DragWindow, SLSPackagesDragWindowRelativeToMouse)
static BOOL IsTakenBy(NSWindow *window, NSPoint point) {
  CFTypeRef region = SLSGetDragRegionLegacy((uint32_t)window.windowNumber);   // the window's own
  return region && CGRegionContainsPoint(region, CGPointMake(point.x - window.frame.origin.x, NSMaxY(window.frame) - point.y));
}
static BOOL gHovers;   // something has moved the pointer without a click
static __weak NSWindow *gInside;
static void Move(NSPoint point) {
  gMoved = gPointer.x > -10000 ? CGSizeMake(round(point.x) - round(gPointer.x), round(gPointer.y) - round(point.y)) : CGSizeZero;
  PointerIsAt(point, gPressed != 0);
  if (gPressed) {
    PostMouse(gPressed == NSEventTypeLeftMouseDown ? NSEventTypeLeftMouseDragged : NSEventTypeRightMouseDragged, YES);
    return;
  }
  NSWindow *window = SRMacWindowAt(point);
  if (window != gInside) {
    Cross(gInside, NSEventTypeMouseExited);
    Cross(window, NSEventTypeMouseEntered);
    gInside = window;
  }
  if (window) {
    gUnder = window;
    PostMouse(NSEventTypeMouseMoved, NO);
  }
}
static void Hover(NSPoint point) {
  NSWindow *window = SRMacWindowAt(point);
  gNothing = nil;
  gHovers = YES;
  if (window && !TrackingAreas(window)) {
    SRMacRefused(@"SkyRoom doesn't know how this version of macOS tells the window of the pointer");
  } else {
    if (gInside) {   // AppKit notices that the pointer leaves a tooltip's place only once it has moved there
      Move(NSMakePoint(gPointer.x + 1, gPointer.y));
    }
    Move(point);
  }
}
static void Drag(NSPoint point) {
  gDrags = YES;
  if (gPressed && gDragged) {
    PointerIsAt(point, YES);
    gRecognized = YES;
    [gDragged setFrameOrigin:NSMakePoint(point.x - gGrip.x, point.y - gGrip.y)];
  } else if (gPressed && SRMacDragHasButton()) {
    PointerIsAt(point, YES);
    gRecognized = YES;
    SRMacDragOver();
  } else if (gPressed) {
    gSent++;
    Move(point);
  }
}
BOOL SRMacIsPressed(void) {
  return gPressed != 0;
}
static BOOL Wheel(NSPoint point, int dx, int dy, int phase) {
  NSWindow *window = SRMacWindowAt(point);
  CGEventRef event = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 2, dy, dx);
  CGEventSetLocation(event, SRMacTurned(point));
  CGEventSetFlags(event, (CGEventFlags)gHeld);
  CGEventSetIntegerValueField(event, 51, window.windowNumber);   // what AppKit takes it from
  CGEventSetWindowLocation(event, CGPointMake(point.x - window.frame.origin.x, NSMaxY(window.frame) - point.y));
  CGEventSetIntegerValueField(event, kCGScrollWheelEventScrollPhase, phase);
  gNothing = nil;
  if (window) {
    [NSApp postEvent:[NSEvent eventWithCGEvent:event] atStart:NO];
  }
  CFRelease(event);
  return window != nil;
}
// Split views, scroll views and lists have their own, whose action is the system's. SwiftUI has an object for each that an app gives it.
static BOOL IsOfTheApp(NSGestureRecognizer *recognizer) {
  id target = recognizer.target;
  Dl_info action;
  if (!target || !recognizer.action || !dladdr((void *)[target methodForSelector:recognizer.action], &action)) {
    return NO;
  }
  BOOL system = !strncmp(action.dli_fname, "/System/", 8);
  return !system || (target != recognizer.view && strstr(action.dli_fname, "SwiftUI"));
}
static void PressMouse(NSWindow *window, NSPoint point, NSEventType down, NSUInteger clicks) {
  PointerIsAt(point, YES);
  gUnder = window;
  if (SRMacIsStatusItem(window) && SRMacToggleStatusItem(window)) {
    PointerIsAt(point, NO);
    gNothing = nil;
    return;
  }
  SRMacRaise(window);
  DragBy(down == NSEventTypeLeftMouseDown && IsTakenBy(window, point) ? window : nil, point);
  gStart = point;
  gPressed = down;
  gClicks = clicks;
  gDrags = NO;
  gNumber++;
  gNothing = nil;
  gUntaken = gUndragged = 0;
  gSent = 2;   // it and the release
  gRecognized = NO;
  for (NSView *view = SRMacViewAt(window, point); view; view = view.superview) {
    for (NSGestureRecognizer *recognizer in view.gestureRecognizers) {
      gRecognized = gRecognized || IsOfTheApp(recognizer);
    }
  }
  PostMouse(gPressed, YES);
}
static void ReleaseMouse(void) {
  if (gPressed) {
    NSEventType up = gPressed == NSEventTypeLeftMouseDown ? NSEventTypeLeftMouseUp : NSEventTypeRightMouseUp;
    gPressed = 0;
    PointerIsAt(gPointer, NO);
    if (SRMacDragHasButton()) {
      SRMacDrop(gDrags);
    } else {
      PostMouse(up, NO);
    }
    gReleased = NSProcessInfo.processInfo.systemUptime;
  }
}
// AppKit's NSClickGestureRecognizer doesn't look at the click count of an event: for a while it takes the next click anywhere for one more, and if that
// was elsewhere, it has lost the first one of a double click.
NSTimeInterval SRMacClickCounts(void) {
  return MAX(0, gReleased + NSEvent.doubleClickInterval + 0.05 - NSProcessInfo.processInfo.systemUptime);
}

// ---------------------------------------------------------------- the keyboard: one with the US layout
// AppKit moves the shortcuts of menus to where the user's layout has their characters.
extern TISInputSourceRef TISCopyInputSourceRefForInputSourceID(CFStringRef identifier);
static TISInputSourceRef Keyboard(void) {
  return TISCopyInputSourceRefForInputSourceID(CFSTR("com.apple.keylayout.US"));
}
SR_INTERPOSE(Keyboard, TISCopyCurrentKeyboardInputSource)
SR_INTERPOSE(Keyboard, TISCopyCurrentKeyboardLayoutInputSource)
SR_INTERPOSE(Keyboard, TISCopyCurrentASCIICapableKeyboardInputSource)
SR_INTERPOSE(Keyboard, TISCopyCurrentASCIICapableKeyboardLayoutInputSource)

typedef struct {
  unsigned short code;   // Carbon's kVK_
  const char *plain, *shifted;
  unichar function;      // of a key without a character
} SRKey;
static const SRKey keys[0x53] = {
  [0x04] = { 0x00, "a", "A" }, { 0x0b, "b", "B" }, { 0x08, "c", "C" }, { 0x02, "d", "D" }, { 0x0e, "e", "E" }, { 0x03, "f", "F" }, { 0x05, "g", "G" },
  { 0x04, "h", "H" }, { 0x22, "i", "I" }, { 0x26, "j", "J" }, { 0x28, "k", "K" }, { 0x25, "l", "L" }, { 0x2e, "m", "M" }, { 0x2d, "n", "N" },
  { 0x1f, "o", "O" }, { 0x23, "p", "P" }, { 0x0c, "q", "Q" }, { 0x0f, "r", "R" }, { 0x01, "s", "S" }, { 0x11, "t", "T" }, { 0x20, "u", "U" },
  { 0x09, "v", "V" }, { 0x0d, "w", "W" }, { 0x07, "x", "X" }, { 0x10, "y", "Y" }, { 0x06, "z", "Z" },
  { 0x12, "1", "!" }, { 0x13, "2", "@" }, { 0x14, "3", "#" }, { 0x15, "4", "$" }, { 0x17, "5", "%" }, { 0x16, "6", "^" }, { 0x1a, "7", "&" },
  { 0x1c, "8", "*" }, { 0x19, "9", "(" }, { 0x1d, "0", ")" },
  { 0x24, "\r", "\r" }, { 0x35, "\x1b", "\x1b" }, { 0x33, "\x7f", "\x7f" }, { 0x30, "\t", "\x19" }, { 0x31, " ", " " },
  { 0x1b, "-", "_" }, { 0x18, "=", "+" }, { 0x21, "[", "{" }, { 0x1e, "]", "}" }, { 0x2a, "\\", "|" }, { 0 }, { 0x29, ";", ":" }, { 0x27, "'", "\"" },
  { 0x32, "`", "~" }, { 0x2b, ",", "<" }, { 0x2f, ".", ">" }, { 0x2c, "/", "?" }, { 0 },
  { 0x7a, .function = NSF1FunctionKey }, { 0x78, .function = NSF2FunctionKey }, { 0x63, .function = NSF3FunctionKey }, { 0x76, .function = NSF4FunctionKey },
  { 0x60, .function = NSF5FunctionKey }, { 0x61, .function = NSF6FunctionKey }, { 0x62, .function = NSF7FunctionKey }, { 0x64, .function = NSF8FunctionKey },
  { 0x65, .function = NSF9FunctionKey }, { 0x6d, .function = NSF10FunctionKey }, { 0x67, .function = NSF11FunctionKey }, { 0x6f, .function = NSF12FunctionKey },
  [0x4a] = { 0x73, .function = NSHomeFunctionKey }, { 0x74, .function = NSPageUpFunctionKey }, { 0x75, .function = NSDeleteFunctionKey },
  { 0x77, .function = NSEndFunctionKey }, { 0x79, .function = NSPageDownFunctionKey }, { 0x7c, .function = NSRightArrowFunctionKey },
  { 0x7b, .function = NSLeftArrowFunctionKey }, { 0x7d, .function = NSDownArrowFunctionKey }, { 0x7e, .function = NSUpArrowFunctionKey },
};
static const SRKey *KeyOf(uint32_t usage) {
  return usage < sizeof keys / sizeof *keys && (keys[usage].plain || keys[usage].function) ? &keys[usage] : NULL;
}

// In the names that app.press takes, whether shift is one of the flags or in the character; nothing for a key without a name.
NSString *SRMacShortcut(NSString *character, NSEventModifierFlags flags) {
  static NSDictionary *names;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    names = @{ @"\r": @"Enter", @"\e": @"Escape", @"\b": @"Backspace", @"\x7f": @"Backspace", @"\t": @"Tab", @"\x19": @"Tab", @" ": @"Space", @"\uF700": @"ArrowUp",
               @"\uF701": @"ArrowDown", @"\uF702": @"ArrowLeft", @"\uF703": @"ArrowRight", @"\uF728": @"Delete", @"\uF729": @"Home", @"\uF72B": @"End",
               @"\uF72C": @"PageUp", @"\uF72D": @"PageDown" };
  });
  unichar c = character.length ? [character characterAtIndex:0] : 0;
  NSString *name = names[character] ?: c >= NSF1FunctionKey && c <= NSF12FunctionKey ? [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1] : character.uppercaseString;
  if (!c || (!names[character] && c > 0x7e && [character rangeOfCharacterFromSet:NSCharacterSet.symbolCharacterSet].length)) {   // of the dictation key
    return @"";
  }
  BOOL shifted = (flags & NSEventModifierFlagShift) || ![character isEqual:character.lowercaseString];
  for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
    if (!names[character] && keys[i].shifted && [character isEqual:@(keys[i].shifted)]) {
      shifted = YES;
      name = @(keys[i].plain).uppercaseString;
    }
  }
  NSMutableArray *parts = [NSMutableArray array];
  if (flags & NSEventModifierFlagCommand) {
    [parts addObject:@"Meta"];
  }
  if (flags & NSEventModifierFlagControl) {
    [parts addObject:@"Control"];
  }
  if (flags & NSEventModifierFlagOption) {
    [parts addObject:@"Alt"];
  }
  if (shifted) {
    [parts addObject:@"Shift"];
  }
  [parts addObject:name];
  return [parts componentsJoinedByString:@"+"];
}

static void PostKey(NSEventType type, NSString *characters, NSString *plain, unsigned short code, NSEventModifierFlags flags) {
  [NSApp postEvent:[NSEvent keyEventWithType:type location:NSZeroPoint modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime
                                windowNumber:NSApp.keyWindow.windowNumber context:nil characters:characters charactersIgnoringModifiers:plain isARepeat:NO keyCode:code]
           atStart:NO];
}
static NSString *WhyNot(NSString *key) {
  NSMenuItem *item = SRMacItemWith(key, NSApp.mainMenu);
  return item && !item.enabled ? [NSString stringWithFormat:@"%@ is of the menu item \"%@\", which is disabled", key, item.title] : [NSString stringWithFormat:@"nothing in the app takes %@", key];
}
static void Key(uint32_t usage, BOOL down) {
  static const struct {
    unsigned short code;
    NSEventModifierFlags flag;
  } modifiers[] = { { 0x3b, NSEventModifierFlagControl }, { 0x38, NSEventModifierFlagShift }, { 0x3a, NSEventModifierFlagOption }, { 0x37, NSEventModifierFlagCommand } };
  if (usage >= 0xe0 && usage < 0xe4) {
    NSEventModifierFlags flag = modifiers[usage - 0xe0].flag;
    gHeld = down ? gHeld | flag : gHeld & ~flag;
    PostKey(NSEventTypeFlagsChanged, @"", @"", modifiers[usage - 0xe0].code, gHeld);
    return;
  }
  const SRKey *key = KeyOf(usage);
  if (!key) {
    return;
  }
  if (key->code == kVK_Escape && SRMacDragHasButton()) {
    SRMacCancelDrag();
    return;
  }
  NSEventModifierFlags flags = gHeld;
  NSString *plain = key->function ? [NSString stringWithCharacters:&key->function length:1] : @(gHeld & NSEventModifierFlagShift ? key->shifted : key->plain), *typed = plain;
  if (key->function) {
    BOOL arrow = key->function <= NSRightArrowFunctionKey;
    flags |= NSEventModifierFlagFunction | (arrow ? NSEventModifierFlagNumericPad : 0);
  } else if (gHeld & NSEventModifierFlagControl) {
    unichar c = [plain characterAtIndex:0];
    c = c >= '@' && c < 0x7f ? c & 0x1f : c;
    typed = [NSString stringWithCharacters:&c length:1];
  } else if (gHeld & NSEventModifierFlagCommand) {
    typed = @(key->plain);
  }
  if (down) {
    NSMenu *menu = SRMacOpenMenu();
    gNothing = menu ? (key->code == kVK_Return && !menu.highlightedItem ? @"no item of the open menu is highlighted" : nil)
             : NSApp.keyWindow ? nil : (gKey = SRMacShortcut(plain, gHeld));   // only a menu or a shortcut can take it
  }
  PostKey(down ? NSEventTypeKeyDown : NSEventTypeKeyUp, typed, plain, key->code, flags);
}

void SRMacReleaseInput(void) {
  SRMacCancelDrag();
  ReleaseMouse();
  for (uint32_t usage = 0xe0; gHeld; usage++) {
    Key(usage, NO);
  }
}
void SRMacPressReturn(void) {
  Key(0x28, YES);
  Key(0x28, NO);
}

// ---------------------------------------------------------------- text
static id<NSTextInputClient> TextInput(void) {
  NSResponder *first = NSApp.keyWindow.firstResponder;
  BOOL readOnly = [first isKindOfClass:NSTextView.class] && ![(NSTextView *)first isEditable];
  return [first conformsToProtocol:@protocol(NSTextInputClient)] && !readOnly ? (id)first : nil;
}

static BOOL IsWaiting(void) {
  NSEventMask input = NSEventMaskLeftMouseDown | NSEventMaskLeftMouseUp | NSEventMaskRightMouseDown | NSEventMaskRightMouseUp | NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged |
                     NSEventMaskRightMouseDragged | NSEventMaskScrollWheel | NSEventMaskKeyDown | NSEventMaskKeyUp | NSEventMaskFlagsChanged;
  return SRMacDragIsWaiting() || [NSApp nextEventMatchingMask:input untilDate:nil inMode:@"SkyRoomInput" dequeue:NO];   // in one of the app's modes its blocks would run in here: one that opens an alert keeps the script
}

static void WhenTaken(dispatch_block_t then) {
  SRRunOnMain(IsWaiting() ? 5 : 0, ^{
    if (IsWaiting()) {
      WhenTaken(then);
    } else {
      then();
    }
  });
}

// ---------------------------------------------------------------- scrolling
// How far a clip view can go towards the edge.
static CGFloat Left(NSClipView *clip, NSString *edge, NSRect *end) {
  BOOL up = [edge isEqual:@"top"], vertical = up || [edge isEqual:@"bottom"];
  CGFloat far = (up ? !clip.flipped : vertical ? clip.flipped : [edge isEqual:@"right"]) ? 1e7 : -1e7;
  *end = [clip constrainBoundsRect:NSOffsetRect(clip.bounds, vertical ? 0 : far, vertical ? far : 0)];
  return vertical ? fabs(end->origin.y - clip.bounds.origin.y) : fabs(end->origin.x - clip.bounds.origin.x);
}
// A point in a window, which stays when others open and close
static NSArray<NSNumber *> *Spot(NSWindow *window, NSPoint p) {
  return window ? @[ @(window.windowNumber), @(p.x), @(p.y) ] : nil;
}
static NSDictionary *Scroll(NSArray<NSNumber *> *spot, NSString *edge) {
  NSRect end;
  NSScrollView *scroll = nil;
  NSWindow *window = [NSApp windowWithWindowNumber:spot.firstObject.integerValue];
  NSPoint point = [window convertPointToScreen:NSMakePoint(spot[1].doubleValue, spot[2].doubleValue)];
  for (NSView *view = window.visible ? SRMacViewAt(window, point) : nil; view; view = view.superview) {
    if ([view isKindOfClass:NSScrollView.class]) {
      scroll = scroll ?: (NSScrollView *)view;
      if (Left([(NSScrollView *)view contentView], edge, &end) >= 1) {
        scroll = (NSScrollView *)view;
        break;
      }
    }
  }
  if (!scroll) {
    return nil;
  }
  NSClipView *clip = scroll.contentView;
  NSRect now = clip.bounds;
  CGFloat left = Left(clip, edge, &end), page = 0.8 * (end.origin.y != now.origin.y ? now.size.height : now.size.width), way = left > page ? page / left : 1;
  if (left < 1) {
    return @{ @"left": @0, @"reserve": @0 };
  }
  [clip scrollToPoint:NSMakePoint(now.origin.x + way * (end.origin.x - now.origin.x), now.origin.y + way * (end.origin.y - now.origin.y))];
  [scroll reflectScrolledClipView:clip];
  return @{ @"left": @(Left(clip, edge, &end)), @"reserve": @0 };
}
static void FindScrollable(NSView *view, NSMutableArray<NSScrollView *> *out) {
  NSRect end;
  for (NSString *edge in [view isKindOfClass:NSScrollView.class] ? @[ @"bottom", @"top" ] : @[]) {
    if (Left([(NSScrollView *)view contentView], edge, &end) >= 1) {
      [out addObject:(NSScrollView *)view];
      break;
    }
  }
  for (NSView *child in view.hiddenOrHasHiddenAncestor ? @[] : view.subviews) {
    FindScrollable(child, out);
  }
}
// The parts of the key window that scroll up or down, the largest first.
static NSArray<NSScrollView *> *ScrollableParts(void) {
  NSMutableArray<NSScrollView *> *found = [NSMutableArray array];
  FindScrollable(NSApp.keyWindow._borderView, found);
  [found sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSScrollView *a, NSScrollView *b) {
    return [@(b.frame.size.width * b.frame.size.height) compare:@(a.frame.size.width * a.frame.size.height)];
  }];
  return found;
}
// A rectangle in a view, in the coordinates that scripts use.
static CGRect OnScreen(NSView *view, NSRect rect) {
  return SRMacFromScreen([view.window convertRectToScreen:[view convertRect:rect toView:nil]], SRMacBounds().origin);
}
static NSArray *Scrollable(void) {
  NSMutableArray *points = [NSMutableArray array];
  for (NSScrollView *scroll in ScrollableParts()) {
    NSRect rect = NSIntersectionRect(scroll.visibleRect, scroll.bounds);
    if (!NSIsEmptyRect(rect)) {
      CGRect seen = OnScreen(scroll, rect);
      NSRect there = [scroll convertRect:rect toView:nil];
      [points addObject:@[ @(CGRectGetMidX(seen)), @(CGRectGetMidY(seen)), Spot(scroll.window, NSMakePoint(NSMidX(there), NSMidY(there))) ]];
    }
  }
  return points;
}
static NSDictionary *Beyond(void) {
  NSScrollView *scroll = ScrollableParts().firstObject;
  if (!scroll || [scroll.documentView isKindOfClass:NSTableView.class] || [scroll.documentView isKindOfClass:NSText.class]) {
    return nil;
  }
  CGRect r = OnScreen(scroll.documentView, scroll.documentView.bounds), seen = OnScreen(scroll, scroll.bounds);
  NSRect end;
  return @{ @"left": @(CGRectGetMinX(r)), @"right": @(CGRectGetMaxX(r)), @"top": @(CGRectGetMinY(r)), @"bottom": @(CGRectGetMaxY(r)),
            @"seenTop": @(CGRectGetMinY(seen)), @"seenBottom": @(CGRectGetMaxY(seen)),
            @"above": @(Left(scroll.contentView, @"top", &end)), @"below": @(Left(scroll.contentView, @"bottom", &end)) };
}

void SRMacInstallInput(JSValue *ui) {
  // press(x, y, button, clicks): the mouse goes down there; in a window that isn't key only once that is, as a click just brings it to the front
  ui[@"press"] = ^JSValue *(double x, double y, NSString *button, NSUInteger clicks) {
    NSPoint point = clicks > 1 ? gPointer : SRMacOnScreen(CGPointMake(x, y));   // where x, y is on the screen changes with the windows
    NSWindow *window = NSEqualPoints(point, gAt) && gAimed ? gAimed : SRMacWindowAt(point);
    if (!window) {
      return SRThrow([NSString stringWithFormat:@"there is no window at (%g, %g)", x, y]);
    }
    if (clicks > 1 && window != gUnder) {
      return SRThrow([NSString stringWithFormat:@"after the first click another window is at (%g, %g)", x, y]);
    }
    if (gHovers && clicks == 1) {   // it comes along
      Move(point);
    }
    PressMouse(window, point, [button isEqual:@"right"] ? NSEventTypeRightMouseDown : NSEventTypeLeftMouseDown, clicks);
    SRScriptHolds(@"mouse", YES);
    return nil;
  };
  ui[@"release"] = ^{
    ReleaseMouse();
    SRScriptHolds(@"mouse", NO);
  };
  // clickCounts(): for how many seconds the last click still counts as the first one of a double click
  ui[@"clickCounts"] = ^double {
    return SRMacClickCounts();
  };
  // drag(dx, dy): the pointer goes that far from where the mouse went down; x, y would change with the windows
  ui[@"drag"] = ^JSValue *(double dx, double dy) {
    Drag(NSMakePoint(gStart.x + dx, gStart.y - dy));
    return gPressed ? nil : SRThrow(@"the mouse isn't down: an item in the menu bar has only opened");
  };
  ui[@"move"] = ^(double x, double y) {
    Hover(SRMacOnScreen(CGPointMake(x, y)));
  };
  // wheel(dx, dy): at the pointer, in points, to the right and down; false if it is over no window
  ui[@"wheel"] = ^BOOL(double dx, double dy) {
    return Wheel(gPointer, -round(dx), -round(dy), 0);
  };
  ui[@"key"] = ^(uint32_t usage, BOOL down) {
    Key(usage, down);
    SRScriptHolds(@(usage), down);
  };
  // afterKeys(fn): fn called once the app has taken what was posted before
  ui[@"afterKeys"] = ^(JSValue *fn) {
    WhenTaken(SRInScript(^{
      [fn callWithArguments:@[]];
    }));
  };
  // spot(x, y): what is there for scroll(), however long that takes: where x, y is on the screen changes with the windows
  ui[@"spot"] = ^JSValue *(double x, double y) {
    NSPoint point = SRMacOnScreen(CGPointMake(x, y));
    NSWindow *window = SRMacWindowAt(point);
    return SRToJS(Spot(window, [window convertPointFromScreen:point]));
  };
  // scroll(x, y, edge, spot): what is at the spot, wherever x, y is by now, goes on by a page towards the edge; how much is left after that, or nothing if it doesn't scroll
  ui[@"scroll"] = ^JSValue *(double x, double y, NSString *edge, JSValue *spot) {
    return SRToJS(Scroll(spot.isObject ? [spot toArray] : nil, edge));
  };
  // scrollable(): the middle of each part of the key window that scrolls up or down, and its spot, the largest first
  ui[@"scrollable"] = ^JSValue *(void) {
    return SRToJS(Scrollable());
  };
  // beyond(): of the largest part of the key window that scrolls up or down, where all its content is { left, right, top,
  // bottom }, where it shows { seenTop, seenBottom } and how far it can go { above, below }; undefined if nothing does. Not of a table,
  // whose header has the rows, nor of a text, which is one element.
  ui[@"beyond"] = ^JSValue *(void) {
    return SRToJS(Beyond());
  };
  // nothing(): why nothing came of the last input, or undefined
  ui[@"nothing"] = ^JSValue *(void) {
    return SRToJS(gNothing && gNothing == gKey ? WhyNot(gKey) : gNothing);
  };
  // missed(): whether a click or a drag went through the whole window and nothing took it, once for each
  ui[@"missed"] = ^BOOL(void) {
    BOOL missed = gUntaken >= gSent && !gRecognized;
    gUntaken = 0;
    return missed;
  };
  // undragged(): whether nothing took any of the moves of a drag
  ui[@"undragged"] = ^BOOL(void) {
    return gUndragged && gUndragged == gSent - 2 && !gRecognized;
  };
  ui[@"inMenu"] = ^BOOL(void) {
    return SRMacOpenMenu() != nil;
  };
  ui[@"handlingInput"] = ^BOOL(void) {
    return IsWaiting();
  };
  // type(string): into the focused text input, one character at a time; false if none has focus
  ui[@"type"] = ^BOOL(NSString *text) {
    gNothing = nil;
    __block BOOL focused = YES;
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *character, NSRange r, NSRange around, BOOL *stop) {
      id<NSTextInputClient> input = TextInput();
      [input insertText:character replacementRange:NSMakeRange(NSNotFound, 0)];
      *stop = !(focused = input != nil);
    }];
    SRMacEndEvent();
    return focused;
  };
  // fill(string): the focused text input's text replaced with it; false if none has focus
  ui[@"fill"] = ^BOOL(NSString *text) {
    gNothing = nil;
    id<NSTextInputClient> input = TextInput();
    [(id)input selectAll:nil];
    [input insertText:text replacementRange:NSMakeRange(NSNotFound, 0)];
    SRMacEndEvent();
    return input != nil;
  };
}

// ---------------------------------------------------------------- of a UI test (xctest/target.m)
id SRMacTestElementAt(CGPoint p) {
  NSPoint point = SRMacTurned(p);
  NSWindow *window = SRMacWindowAt(point);
  id found = NSAccessibilityUnignoredAncestor([window accessibilityHitTest:point]) ?: window;
  if ([found isKindOfClass:NSScrollView.class]) {   // AppKit finds no content of SwiftUI in it
    for (id child in [found accessibilityChildren].reverseObjectEnumerator) {
      if (![child isKindOfClass:NSView.class] && NSPointInRect(point, [child accessibilityFrame])) {
        return NSAccessibilityUnignoredAncestor([child accessibilityHitTest:point]) ?: found;
      }
    }
  }
  return found;
}
void SRMacTestMove(CGPoint p) {
  Hover(SRMacTurned(p));
}
BOOL SRMacTestPress(CGPoint p, BOOL right, NSUInteger clicks) {
  NSPoint point = SRMacTurned(p);
  NSWindow *window = SRMacWindowAt(point);
  if (window) {
    if (clicks == 1) {
      Move(point);
    }
    PressMouse(window, point, right ? NSEventTypeRightMouseDown : NSEventTypeLeftMouseDown, clicks);
  }
  return window != nil;
}
BOOL SRMacTestDrag(CGPoint p) {
  Drag(SRMacTurned(p));
  return gPressed != 0;
}
BOOL SRMacTestScroll(CGPoint p, int dx, int dy, int phase) {
  return Wheel(SRMacTurned(p), dx, dy, phase);
}
NSString *SRMacTestRefused(void) {
  NSString *refused = gRefused;
  gRefused = nil;
  return refused;
}
void SRMacTestRelease(void) {
  ReleaseMouse();
}
NSEventModifierFlags SRMacTestHold(NSEventModifierFlags flags) {
  static const NSEventModifierFlags all[] = { NSEventModifierFlagControl, NSEventModifierFlagShift, NSEventModifierFlagOption, NSEventModifierFlagCommand };
  NSEventModifierFlags before = gHeld;
  for (uint32_t i = 0; i < sizeof all / sizeof *all; i++) {
    if ((flags ^ before) & all[i]) {
      Key(0xe0 + i, (flags & all[i]) != 0);
    }
  }
  return before;
}
BOOL SRMacTestKey(NSString *character) {
  NSString *typed = @{ @"\n": @"\r", @"\x03": @"\r", @"\b": @"\x7f" }[character] ?: character;
  for (uint32_t usage = 0; usage < sizeof keys / sizeof *keys; usage++) {
    const SRKey *key = KeyOf(usage);
    BOOL plain = key && (key->function ? [typed isEqual:[NSString stringWithCharacters:&key->function length:1]] : [typed isEqual:@(key->plain)]);
    if (plain || (key && key->shifted && [typed isEqual:@(key->shifted)])) {
      NSEventModifierFlags before = SRMacTestHold(gHeld | (plain ? 0 : NSEventModifierFlagShift));
      Key(usage, YES);
      Key(usage, NO);
      SRMacTestHold(before);
      return YES;
    }
  }
  return NO;
}
BOOL SRMacTestInsert(NSString *character) {
  id<NSTextInputClient> input = TextInput();
  [input insertText:character replacementRange:NSMakeRange(NSNotFound, 0)];
  SRMacEndEvent();
  return input != nil;
}
void SRMacTestWhenTaken(dispatch_block_t then) {
  WhenTaken(^{
    if (SRMacIsChoosing()) {
      SRRunOnMain(5, ^{
        SRMacTestWhenTaken(then);
      });
    } else {
      then();
    }
  });
}
