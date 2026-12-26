// session.m — window + framebuffer + input for one sim app (see session.h).
#import "session.h"
#import "device/environment.h"
#import "scriptrun.h"
#import "spawn.h"
#import "template.h"
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>
#import <CoreMedia/CoreMedia.h>
#import <ImageIO/ImageIO.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <pwd.h>
#include <mach/notify.h>
#include "protocol.h"
#include "template_proto.h"
#import "mirrorwindow.h"
#import "stateview.h"
#import "inspector/inspector.h"
#import "inspector/layermirror.h"
#import "png/png.h"
#import "window.h"

// ---------------------------------------------------------------- content view: forwards mouse/keyboard to the app
// Keys go to the app as keys (SR_IN_KEY_*, the hid module), except while a text input in the app has focus
// (SR_MSG_TEXT_STATE): then they go through this view's NSTextInputContext, the Mac's input methods, and what they type
// goes to the app as text (SR_MSG_TEXT, the textinput module): commits, and marked text while composing. Keys they
// don't type with (arrows, Return, Delete, Escape: -doCommandBySelector:) and ⌘/⌃ shortcuts still go as keys.
@interface SRView : NSView <NSTextInputClient>
@property mach_port_t inputPort;
@property NSSize pointSize;   // the app's screen in points; the view may be scaled (window resized)
@property (nonatomic) BOOL takesInput;   // what a person does in this view goes to the app; turned off, it lets go of what is held
@property (copy) dispatch_block_t onInput;   // a person did something, here or elsewhere: all that is sent to the app is theirs
- (void)textInputFocused:(BOOL)focused caret:(NSRect)caret;
- (void)deliver:(sr_input_msg_t *)m;
- (void)deliverText:(uint32_t)kind text:(NSString *)text selection:(NSRange)sel;
@end
@implementation SRView {
  BOOL _textFocused;            // a text input in the app has keyboard focus
  NSRect _caret;                // where its marked text or caret is, in app points (empty: not known)
  NSEvent *_keyEvent;           // the key down the input context is handling
  BOOL _keyUsed;                // and whether it typed with it or sent it on
  NSString *_marked;            // the marked text, while composing
  NSRange _markedSelection;
  NSMutableIndexSet *_keysDown; // keys sent down to the app, to send up
  BOOL _touching;
  NSPoint _touch;
  NSMutableIndexSet *_gestures;   // of the trackpad, begun and not over: 0 a scroll, else SR_GESTURE_…
  id _keyUpMonitor;
}
- (BOOL)acceptsFirstResponder {
  return YES;
}
// AppKit doesn't send a key up to the window while ⌘ is held (-[NSApplication sendEvent:] drops it). The app would never
// see ⌘V's V go up, and UIKit ignores a key down for a key it thinks is still held, so every ⌘ shortcut would work only
// once. A local monitor sees those key ups as they come off the queue: pass them on.
- (void)viewDidMoveToWindow {
  if (_keyUpMonitor) {
    [NSEvent removeMonitor:_keyUpMonitor];
  }
  _keyUpMonitor = nil;
  if (!self.window) {
    return;
  }
  __weak SRView *weakSelf = self;
  _keyUpMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyUp handler:^NSEvent *(NSEvent *e) {
    SRView *v = weakSelf;
    if (v && e.window == v.window && v.window.firstResponder == v && (e.modifierFlags & NSEventModifierFlagCommand)) {
      [v keyUp:e];
    }
    return e;
  }];
}
- (void)dealloc {
  if (_keyUpMonitor) {
    [NSEvent removeMonitor:_keyUpMonitor];
  }
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
  return YES;
}
- (BOOL)isFlipped {
  return YES;
}
- (void)post:(sr_input_msg_t *)m {
  if (_takesInput) {
    [self deliver:m];
  }
}
- (void)deliver:(sr_input_msg_t *)m {
  if (!self.inputPort) {
    return;
  }
  self.onInput();
  m->h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
  m->h.msgh_size = sizeof *m;
  m->h.msgh_remote_port = self.inputPort;
  m->h.msgh_id = SR_MSG_INPUT;
  mach_msg(&m->h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof *m, 0, 0, 0, 0);
}
- (CGFloat)scale {   // view points per sim point
  return NSWidth(self.bounds) / self.pointSize.width;
}
- (NSPoint)simPoint:(NSEvent *)e {   // points in sim UI coordinate space
  NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
  CGFloat s = self.scale;
  return NSMakePoint(p.x / s, p.y / s);
}
- (void)send:(uint32_t)kind event:(NSEvent *)e {
  NSPoint p = [self simPoint:e];
  sr_input_msg_t m = {0};
  m.kind = kind;
  m.x = p.x;
  m.y = p.y;
  if (kind == SR_IN_KEY_DOWN || kind == SR_IN_KEY_UP) {
    m.keycode = e.keyCode;
    m.modifiers = (uint32_t)e.modifierFlags;
    strlcpy(m.text, e.characters.UTF8String ?: "", sizeof m.text);
  }
  [self post:&m];
}
- (void)mouseDown:(NSEvent *)e {
  if (!_takesInput) {
    return;
  }
  _touching = YES;
  _touch = [self simPoint:e];
  [self send:SR_IN_TOUCH_BEGAN event:e];
}
- (void)mouseDragged:(NSEvent *)e {
  if (_touching) {
    _touch = [self simPoint:e];
    [self send:SR_IN_TOUCH_MOVED event:e];
  }
}
- (void)mouseUp:(NSEvent *)e {
  if (_touching) {
    _touching = NO;
    [self send:SR_IN_TOUCH_ENDED event:e];
  }
}
- (void)setTakesInput:(BOOL)on {
  if (!on) {
    [self releaseInput];
  }
  _takesInput = on;
}
- (void)releaseInput {
  if (_touching) {
    _touching = NO;
    sr_input_msg_t m = { .kind = SR_IN_TOUCH_ENDED, .x = _touch.x, .y = _touch.y };
    [self post:&m];
  }
  [_keysDown enumerateIndexesUsingBlock:^(NSUInteger code, BOOL *stop) {
    sr_input_msg_t m = { .kind = SR_IN_KEY_UP, .keycode = (uint32_t)code };
    [self post:&m];
  }];
  [_keysDown removeAllIndexes];
  if ([_gestures containsIndex:0]) {
    sr_scroll_payload_t d = { .phase = NSEventPhaseCancelled };
    [self postGesture:0 phase:NSEventPhaseCancelled at:NSZeroPoint payload:&d size:sizeof d];
  }
  for (uint32_t type = SR_GESTURE_MAGNIFY; type <= SR_GESTURE_ROTATE; type++) {
    if ([_gestures containsIndex:type]) {
      sr_gesture_payload_t g = { .phase = NSEventPhaseCancelled, .type = type };
      [self postGesture:type phase:NSEventPhaseCancelled at:NSZeroPoint payload:&g size:sizeof g];
    }
  }
  if (_marked) {
    [self unmarkText];
    [self.inputContext discardMarkedText];
  }
}
// Trackpad gestures become touches in the app (the hid module): a two-finger scroll is one finger dragging the content
// (phases drive touch down/up; macOS momentum is dropped, UIKit flings from the lift velocity), magnify/rotate are a
// two-finger pinch/rotation around the cursor, and a smart magnify is a double tap.
- (void)scrollWheel:(NSEvent *)e {
  CGFloat s = self.scale;   // content follows the fingers at any window size
  sr_scroll_payload_t d = { (float)(e.scrollingDeltaX / s), (float)(e.scrollingDeltaY / s), (uint32_t)e.phase, (uint32_t)e.momentumPhase,
                            e.timestamp };
  if (!e.hasPreciseScrollingDeltas) {
    d.dx *= 10;
    d.dy *= 10;
  }
  [self postGesture:0 phase:e.phase at:[self simPoint:e] payload:&d size:sizeof d];
}
- (void)postGesture:(uint32_t)type phase:(NSEventPhase)phase at:(NSPoint)p payload:(const void *)payload size:(size_t)size {
  if (!_takesInput) {
    return;
  }
  _gestures = _gestures ?: [NSMutableIndexSet indexSet];
  if (phase & (NSEventPhaseEnded | NSEventPhaseCancelled)) {
    [_gestures removeIndex:type];
  } else if (phase) {
    [_gestures addIndex:type];
  }
  sr_input_msg_t m = { .kind = type ? SR_IN_GESTURE : SR_IN_SCROLL, .x = p.x, .y = p.y };
  memcpy(m.text, payload, size);
  [self post:&m];
}
- (void)sendGesture:(uint32_t)type event:(NSEvent *)e magnification:(CGFloat)mag rotation:(CGFloat)rot {
  sr_gesture_payload_t g = { (float)mag, (float)rot, (uint32_t)e.phase, type };
  [self postGesture:type phase:e.phase at:[self simPoint:e] payload:&g size:sizeof g];
}
- (void)magnifyWithEvent:(NSEvent *)e {
  [self sendGesture:SR_GESTURE_MAGNIFY event:e magnification:e.magnification rotation:0];
}
- (void)rotateWithEvent:(NSEvent *)e {
  [self sendGesture:SR_GESTURE_ROTATE event:e magnification:0 rotation:e.rotation];
}
- (void)smartMagnifyWithEvent:(NSEvent *)e {
  [self send:SR_IN_SMART_MAGNIFY event:e];
}
- (void)sendKeyDown:(NSEvent *)e {
  if (!_keysDown) {
    _keysDown = [NSMutableIndexSet indexSet];
  }
  [_keysDown addIndex:e.keyCode];
  [self send:SR_IN_KEY_DOWN event:e];
}
// Return then presses the default button, Tab goes on to the others, and the rest beeps.
- (void)keyDown:(NSEvent *)e {
  if (!_takesInput || !self.inputPort) {
    [super keyDown:e];
    return;
  }
  if (!_textFocused || (e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) {
    [self sendKeyDown:e];
    return;
  }
  _keyEvent = e;
  _keyUsed = NO;
  [self.inputContext handleEvent:e];
  if (!_keyUsed) {
    [self sendKeyDown:e];   // the input context did nothing with it
  }
  _keyEvent = nil;
}
- (void)keyUp:(NSEvent *)e {
  if (![_keysDown containsIndex:e.keyCode]) {
    return;   // it typed text: the app saw no key down
  }
  [_keysDown removeIndex:e.keyCode];
  [self send:SR_IN_KEY_UP event:e];
}
// SimRun keeps the standard Mac keys, ⌘R, and ⌥⌘ with its letters. Every other key with ⌘ is the app's, also one that the menus
// have for SimRun's own windows.
- (BOOL)performKeyEquivalent:(NSEvent *)e {
  NSEventModifierFlags held = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption | NSEventModifierFlagControl);
  NSString *key = [e charactersByApplyingModifiers:NSEventModifierFlagCommand].lowercaseString ?: @"";
  if (held != NSEventModifierFlagCommand || self.window.firstResponder != self || [@"qwmhrzxcva,`" containsString:key]) {
    return [super performKeyEquivalent:e];
  }
  [self keyDown:e];
  return YES;
}

// ---------------------------------------------------------------- the Mac's input methods (NSTextInputClient)
// The view keeps no text: it knows only the marked text, as if that were the whole document.
- (void)sendText:(uint32_t)kind text:(NSString *)text selection:(NSRange)sel {
  if (_takesInput) {
    [self deliverText:kind text:text selection:sel];
  }
}
- (void)deliverText:(uint32_t)kind text:(NSString *)text selection:(NSRange)sel {
  if (!self.inputPort) {
    return;
  }
  self.onInput();
  sr_text_msg_t m = {0};
  m.kind = kind;
  m.sel_location = (uint32_t)sel.location;
  m.sel_length = (uint32_t)sel.length;
  strlcpy(m.text, text.UTF8String ?: "", sizeof m.text);
  m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0);
  m.h.msgh_size = sizeof m;
  m.h.msgh_remote_port = self.inputPort;
  m.h.msgh_id = SR_MSG_TEXT;
  mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, 0, 0, 0);
}
static NSString *SRPlainString(id s) {
  return [s isKindOfClass:NSAttributedString.class] ? [s string] : s;
}
- (void)insertText:(id)string replacementRange:(NSRange)replacementRange {
  NSString *s = SRPlainString(string);
  _keyUsed = YES;
  _marked = nil;
  // in pieces that fit, split between characters: the first takes the marked text's place, the rest follow it
  NSMutableString *piece = [NSMutableString string];
  __block BOOL sent = NO;
  void (^flush)(void) = ^{
    [self sendText:SR_TEXT_INSERT text:piece selection:NSMakeRange(0, 0)];
    [piece setString:@""];
    sent = YES;
  };
  [s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByComposedCharacterSequences
                     usingBlock:^(NSString *ch, NSRange r, NSRange er, BOOL *stop) {
    if (strlen(piece.UTF8String) + strlen(ch.UTF8String) >= sizeof(((sr_text_msg_t *)0)->text)) {
      flush();
    }
    [piece appendString:ch];
  }];
  if (piece.length || !sent) {
    flush();   // "" too: it removes the marked text
  }
}
- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange replacementRange:(NSRange)replacementRange {
  NSString *s = SRPlainString(string);
  _keyUsed = YES;
  _marked = s.length ? s : nil;
  _markedSelection = selectedRange;
  [self sendText:SR_TEXT_MARK text:s selection:selectedRange];
}
- (void)unmarkText {
  _keyUsed = YES;
  if (!_marked) {
    return;
  }
  _marked = nil;
  [self sendText:SR_TEXT_UNMARK text:@"" selection:NSMakeRange(0, 0)];
}
- (void)doCommandBySelector:(SEL)selector {   // a key the input method doesn't type with: the app gets the key
  if (!_keyEvent || _keyUsed) {
    return;
  }
  _keyUsed = YES;
  [self sendKeyDown:_keyEvent];
}
- (BOOL)hasMarkedText {
  return _marked != nil;
}
- (NSRange)markedRange {
  return _marked ? NSMakeRange(0, _marked.length) : NSMakeRange(NSNotFound, 0);
}
- (NSRange)selectedRange {
  return _marked ? _markedSelection : NSMakeRange(0, 0);
}
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText {
  return @[];
}
- (NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(NSRangePointer)actual {
  if (!_marked) {
    return nil;
  }
  NSRange r = NSIntersectionRange(range, NSMakeRange(0, _marked.length));
  if (actual) {
    *actual = r;
  }
  return [[NSAttributedString alloc] initWithString:[_marked substringWithRange:r]];
}
- (NSUInteger)characterIndexForPoint:(NSPoint)point {
  return NSNotFound;
}
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(NSRangePointer)actual {   // for the candidate window
  if (actual) {
    *actual = range;
  }
  CGFloat s = self.scale;   // not known: the screen's top-left corner
  NSRect r = NSMakeRect(_caret.origin.x * s, _caret.origin.y * s, _caret.size.width * s, _caret.size.height * s);
  return [self.window convertRectToScreen:[self convertRect:r toView:nil]];
}
- (void)textInputFocused:(BOOL)focused caret:(NSRect)caret {
  BOOL moved = !NSEqualRects(caret, _caret);
  _caret = caret;
  if (focused != _textFocused) {
    _textFocused = focused;
    if (!focused && _marked) {   // its text input is gone
      _marked = nil;
      [self.inputContext discardMarkedText];
    }
  }
  if (moved) {
    [self.inputContext invalidateCharacterCoordinates];
  }
}

// Edit menu: its key equivalents (⌘C, ⌘V, ⌘Z…) are matched before -keyDown:, so forward them to the app as typed; a
// click on the menu item sends the app the same shortcut (Mac virtual keycodes, as -keyDown: does).
- (void)editKey:(uint16_t)code modifiers:(NSEventModifierFlags)mods {
  NSEvent *e = NSApp.currentEvent;
  if (e.type == NSEventTypeKeyDown && e.window == self.window) {
    [self keyDown:e];
    return;
  }
  for (int up = 0; up < 2; up++) {
    sr_input_msg_t m = {0};
    m.kind = up ? SR_IN_KEY_UP : SR_IN_KEY_DOWN;
    m.keycode = code;
    m.modifiers = up ? 0 : (uint32_t)mods;   // released with the key, so the app isn't left with ⌘ held
    [self post:&m];
  }
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
  return _takesInput && self.inputPort;
}
- (void)undo:(id)s {                                // Z
  [self editKey:0x06 modifiers:NSEventModifierFlagCommand];
}
- (void)redo:(id)s {
  [self editKey:0x06 modifiers:NSEventModifierFlagCommand | NSEventModifierFlagShift];
}
- (void)cut:(id)s {                                 // X
  [self editKey:0x07 modifiers:NSEventModifierFlagCommand];
}
- (void)copy:(id)s {                                // C
  [self editKey:0x08 modifiers:NSEventModifierFlagCommand];
}
- (void)paste:(id)s {                               // V
  [self editKey:0x09 modifiers:NSEventModifierFlagCommand];
}
- (void)delete:(id)s {                                                       // ⌫
  [self editKey:0x33 modifiers:0];
}
- (void)selectAll:(id)s {                           // A
  [self editKey:0x00 modifiers:NSEventModifierFlagCommand];
}
@end

// ---------------------------------------------------------------- session
extern int fileport_makefd(mach_port_t port);

NSNotificationName const SRSessionControlDidChangeNotification = @"SRSessionControlDidChange";
NSNotificationName const SRSessionConditionsDidChangeNotification = @"SRSessionConditionsDidChange";
// By place name: { x, top: of the screen, scale }
static NSString *const kPlaces = @"SRRunWindows";
static const NSTimeInterval kLate = 5;

@interface SRSession () <SRFrameDelegate>
@end

@implementation SRSession {
  SRMirrorWindow *_window;
  SRView *_view;
  CALayer *_surfaceLayer;
  mach_port_t _port, _scriptPort;
  dispatch_source_t _portSource, _procSource;
  IOSurfaceRef _surface;
  NSMutableDictionary<NSNumber *, id> *_surfaces;   // by ID; those not used for a second go
  NSMutableSet<NSNumber *> *_usedSurfaces;
  BOOL _forgetting;
  NSSize _contentSize;
  CGFloat _contentScale;
  BOOL _exited, _sawFrame, _takesScripts;
  BOOL _late;                          // it has had its time to draw something
  BOOL _placed, _brought, _tookOver;   // the window has had a place; a person has brought it to the front, and taken over
  BOOL _attended;                      // as last told
  NSDate *_lastWatched;
  SRStateView *_stateView;
  uint64_t _drawnAt;   // CLOCK_UPTIME_RAW ns
  NSMutableArray<dispatch_block_t> *_whenUsable;
  dispatch_source_t _outSource;
  NSMutableString *_log;
  NSFileHandle *_logFile;
  NSWindow *_logWindow;
  NSTextView *_logView;
  CFAbsoluteTime _spawnTime;
  uint32_t _shownSurfaceID, _shownChecksum;
  uint64_t _shownSince;   // SIMFB_CHECK diagnostics
  mach_port_t _inspectPort;
  dispatch_source_t _inspectSource;        // the layer tree stream, while watched
  SRLayerMirror *_mirror;
  NSMutableArray *_layerObservers;
  NSHashTable<SRScriptRun *> *_scripts;    // the latest ones
  NSMutableArray *_frameObservers, *_textObservers;                    // other viewers (remote control)
  dispatch_group_t _readers;                                           // frame observers still reading a surface
  BOOL _textFocused;
  NSRect _caret;
  NSMutableDictionary<NSString *, id> *_conditions;
  NSMutableArray<dispatch_block_t> *_whenRead;   // the conditions
  BOOL _asked;                                   // for them
}

- (instancetype)initWithTitle:(NSString *)title screenSize:(NSSize)screenSize cornerRadius:(CGFloat)cornerRadius {
  if (!(self = [super init])) {
    return nil;
  }
  _title = [title copy];
  _surfaces = [NSMutableDictionary dictionary];
  _usedSurfaces = [NSMutableSet set];
  _scripts = [NSHashTable weakObjectsHashTable];
  _frameObservers = [NSMutableArray array];
  _textObservers = [NSMutableArray array];
  _conditions = [NSMutableDictionary dictionary];
  _whenRead = [NSMutableArray array];
  _readers = dispatch_group_create();
  _view = [[SRView alloc] initWithFrame:(NSRect){ NSZeroPoint, screenSize }];
  _view.pointSize = screenSize;
  _view.wantsLayer = YES;
  _view.layer.backgroundColor = NSColor.blackColor.CGColor;
  __weak SRSession *weakSelf = self;
  _view.onInput = ^{
    [weakSelf used];
  };
  _window = [[SRMirrorWindow alloc] initWithScreenView:_view size:screenSize cornerRadius:cornerRadius];
  _window.delegate = self;
  [_window setName:title place:nil];
  _surfaceLayer = [CALayer layer];
  _surfaceLayer.frame = _view.bounds;
  _surfaceLayer.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
  _surfaceLayer.contentsGravity = kCAGravityResize;
  // No implicit animations: every frame swaps `contents`, which would otherwise cross-fade for 0.25 s.
  _surfaceLayer.actions = @{ @"contents": NSNull.null, @"contentsScale": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null };
  [_view.layer addSublayer:_surfaceLayer];
  [_window makeFirstResponder:_view];

  mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &_port);
  mach_port_insert_right(mach_task_self(), _port, _port, MACH_MSG_TYPE_MAKE_SEND);
  _portSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, _port, 0, dispatch_get_main_queue());
  dispatch_source_set_event_handler(_portSource, ^{
    [weakSelf drain];
  });
  mach_port_t port = _port;
  dispatch_source_set_cancel_handler(_portSource, ^{
    mach_port_destruct(mach_task_self(), port, -1, 0);
  });
  dispatch_resume(_portSource);
  return self;
}

// Where the last window of this app on this device was, at its scale. Else, or if another is there, to the right of the other app
// windows (this process's and any standalone viewers'), cascading from the left edge when the screen is full.
- (void)placeWindow {
  NSDictionary *place = _placeName ? [SRDefaults() dictionaryForKey:kPlaces][_placeName] : nil;
  NSPoint last = NSMakePoint([place[@"x"] doubleValue], [place[@"top"] doubleValue]);
  NSScreen *there = NSScreen.mainScreen;
  BOOL free = NO;
  for (NSScreen *screen in place ? NSScreen.screens : @[]) {
    if (NSPointInRect(NSMakePoint(last.x + 60, last.y - 20), screen.visibleFrame)) {
      there = screen;
      free = YES;
    }
  }
  for (SRMirrorWindow *w in NSApp.windows) {
    free &= !(w != _window && w.visible && [w isKindOfClass:SRMirrorWindow.class] && fabs(NSMinX(w.screenFrame) - last.x) < 10 && fabs(NSMaxY(w.screenFrame) - last.y) < 10);
  }
  _window.scale = MIN([place[@"scale"] doubleValue] ?: 1, [_window maxScaleIn:there.visibleFrame]);
  if (free) {
    [_window setScreenTopLeft:last];
    return;
  }
  NSArray *infos = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
  NSSet *owners = [NSSet setWithObjects:NSProcessInfo.processInfo.processName, @"viewer", nil];
  CGFloat maxX = 0, top = 0;
  int n = 0;
  for (NSDictionary *w in infos) {
    if (![owners containsObject:w[(id)kCGWindowOwnerName]] || [w[(id)kCGWindowLayer] intValue] != 0) {
      continue;
    }
    if ([w[(id)kCGWindowNumber] integerValue] == _window.windowNumber) {
      continue;
    }
    CGRect b;
    if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &b) || b.size.height < 100) {
      continue;
    }
    if (CGRectGetMaxX(b) > maxX) {
      maxX = CGRectGetMaxX(b);
      top = b.origin.y;
    }
    n++;
  }
  if (!n) {
    [_window center];
    return;
  }
  NSRect screen = NSScreen.mainScreen.visibleFrame, full = NSScreen.mainScreen.frame;
  NSPoint topLeft = NSMakePoint(maxX + 16, NSMaxY(full) - top);   // CG window bounds are top-left based
  if (topLeft.x + _window.frame.size.width > NSMaxX(screen)) {
    topLeft = NSMakePoint(NSMinX(screen) + 24 * n, NSMaxY(screen) - 24 * n);
  }
  [_window setFrameTopLeftPoint:topLeft];
}
- (void)rememberPlace {
  if (!_placeName) {
    return;
  }
  NSUserDefaults *defaults = SRDefaults();
  NSMutableDictionary *places = [[defaults dictionaryForKey:kPlaces] mutableCopy] ?: [NSMutableDictionary dictionary];
  NSRect screen = _window.screenFrame;
  places[_placeName] = @{ @"x": @(NSMinX(screen)), @"top": @(NSMaxY(screen)), @"scale": @(_window.scale) };
  [defaults setObject:places forKey:kPlaces];
}

- (BOOL)spawnArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env cwd:(NSString *)cwd
        bootstrap:(mach_port_t)bootstrap fds:(const int[3])fds from:(SRTemplate *)launchTemplate error:(NSString **)error {
  __weak SRSession *weakSelf = self;
  pid_t pid = [launchTemplate launchArgv:argv env:env cwd:cwd session:_port bootstrap:bootstrap fds:fds onExit:^(int status) {
    [weakSelf exited:status];
  }];
  if (!pid) {
    // The app's components find this session's port in mach_ports_lookup()[0].
    int r = SRSpawn(argv, env, cwd, _port, bootstrap, fds, &pid);
    if (r) {
      if (error) {
        *error = [NSString stringWithFormat:@"spawn %@: %s", argv.firstObject, strerror(r)];
      }
      return NO;
    }
    _procSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_procSource, ^{
      int status = 0;
      waitpid(pid, &status, 0);
      [weakSelf exited:status];
    });
    dispatch_resume(_procSource);
  }
  _pid = pid;
  _takesScripts = [env indexOfObjectPassingTest:^BOOL(NSString *kv, NSUInteger i, BOOL *stop) {
    return [kv hasPrefix:@"SCRIPT_DISABLE="];
  }] == NSNotFound;
  _spawnTime = CFAbsoluteTimeGetCurrent();
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kLate * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [weakSelf becomeLate];
  });
  return YES;
}

- (void)dealloc {
  dispatch_source_cancel(_portSource);   // one that was never launched
}
- (void)exited:(int)st {
  if (_exited) {
    return;
  }
  _exited = YES;
  if (_procSource) {
    dispatch_source_cancel(_procSource);
  }
  dispatch_source_cancel(_portSource);
  if (_view.inputPort) {
    mach_port_deallocate(mach_task_self(), _view.inputPort);
  }
  _view.inputPort = MACH_PORT_NULL;
  [self noteControl];
  if (_scriptPort) {
    mach_port_deallocate(mach_task_self(), _scriptPort);
  }
  _scriptPort = MACH_PORT_NULL;
  NSArray *observers = [_layerObservers copy];
  SRLayerMirror *mirror = _mirror;
  [_layerObservers removeAllObjects];
  [self stopInspecting];
  for (void (^o)(SRLayerMirror *, NSDictionary *) in observers) {
    o(mirror, nil);
  }
  [_frameObservers removeAllObjects];
  [_textObservers removeAllObjects];
  if (_windowOpen && !_keepsWindow && (_terminated || !st)) {
    [self closeWindow];
  }
  _predecessor = nil;
  if (_logWindow) {
    _logWindow.title = [NSString stringWithFormat:@"%@ — Log (exited)", _title];
  }
  if (self.onExit) {
    self.onExit(self, st);
  }
  self.onExit = nil;   // they keep what keeps this session
  self.onReady = nil;
}

- (NSWindow *)window {
  return _window;
}
- (void)closeWindow {
  [self leaveWindow];
  if (_window.attachedSheet) {
    [_window endSheet:_window.attachedSheet];
  }
  [_window close];
}
- (BOOL)canOpenWindow {
  return _ready || _late;
}
- (void)openWindow:(SROpening)how {
  if (!self.canOpenWindow) {
    _opening = MAX(_opening, how);
    return;
  }
  if ((_exited && !_windowOpen) || how == SROpeningNone || (_windowOpen && how == SROpeningBehind)) {
    return;
  }
  [self willOpenWindow];
  if (!_placed) {
    _placed = YES;
    [self placeWindow];
  }
  _brought |= how == SROpeningFront;
  SROpenWindow(_window, how == SROpeningFront);
  [self noteControl];
}
- (void)willOpenWindow {
  _windowOpen = YES;
  _window.frameHidden = [SRDefaults() boolForKey:SRFrameHidden];
  [self showControl];
  if (_surface) {   // a closed window's layer is left alone; catch up with the app
    _surfaceLayer.contents = (__bridge id)_surface;
  }
}
// The window of `old`, which has ended, becomes this one: in its place, for whoever was at it.
- (void)takePlaceOf:(SRSession *)old {
  SRMirrorWindow *before = old->_window;
  BOOL key = before.keyWindow, minimized = before.miniaturized;
  _tookOver = old->_tookOver;
  [self willOpenWindow];
  _placed = YES;
  _brought = old->_brought;
  _window.scale = before.scale;
  [_window setScreenTopLeft:NSMakePoint(NSMinX(before.screenFrame), NSMaxY(before.screenFrame))];
  if (minimized) {
    [_window miniaturize:nil];
  } else {
    [_window orderWindow:NSWindowAbove relativeTo:before.windowNumber];
  }
  SRInspector *inspector = old->_inspector;
  old->_inspector = nil;
  self.inspector = inspector;
  if (key) {
    [_window makeKeyWindow];
  }
  [self noteControl];
  [old closeWindow];
}

- (void)becomeLate {
  if (_ready || _exited) {
    return;
  }
  _late = YES;
  [self showState:self.whileStarting ? self.whileStarting() : nil];
  [self openAsAsked];
}
- (void)becomeReady {
  if (_ready || _exited) {
    return;
  }
  _ready = YES;
  [self showState:nil];
  [self openAsAsked];
  if (self.onReady) {
    self.onReady(self);
  }
}
- (void)openAsAsked {
  if (_predecessor.windowOpen) {
    [self takePlaceOf:_predecessor];
  }
  _predecessor = nil;
  [self openWindow:_opening];
  _opening = SROpeningNone;
}

- (void)showState:(SRStateView *)view {
  [_stateView removeFromSuperview];
  _stateView = view;
  _surfaceLayer.opacity = view ? 0.35 : 1;
  if (view) {
    [_view addSubview:view];
    SRAnnounce(_window, view.summary);
  }
}

- (void)captureOutputFrom:(int)fd {
  _log = [NSMutableString string];
  struct passwd *pw = getpwuid(getuid());   // not $HOME, which may be the simulated device's data dir
  NSString *dir = [@(pw ? pw->pw_dir : "/tmp") stringByAppendingPathComponent:@"Library/Logs/SimRun"];
  [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
  NSString *path = [dir stringByAppendingPathComponent:[_title stringByAppendingPathExtension:@"log"]];
  [NSFileManager.defaultManager createFileAtPath:path contents:nil attributes:nil];
  _logPath = path;
  _logFile = [NSFileHandle fileHandleForWritingAtPath:path];
  fcntl(fd, F_SETFL, O_NONBLOCK);
  dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, dispatch_get_main_queue());
  __weak SRSession *weakSelf = self;
  dispatch_source_set_event_handler(src, ^{
    char buf[16384];
    ssize_t n;
    while ((n = read(fd, buf, sizeof buf)) > 0) {
      [weakSelf appendOutput:[NSData dataWithBytes:buf length:n]];
    }
    if (n == 0 || !weakSelf) {
      dispatch_source_cancel(src);   // EOF: the app (and anything it spawned) closed its output
    }
  });
  dispatch_source_set_cancel_handler(src, ^{
    close(fd);
  });
  dispatch_resume(src);
  _outSource = src;
}
- (void)appendOutput:(NSData *)d {
  [_logFile writeData:d];
  NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:d encoding:NSISOLatin1StringEncoding];
  if (!s) {
    return;
  }
  [_log appendString:s];
  if (_log.length > 2000000) {
    [_log deleteCharactersInRange:NSMakeRange(0, _log.length - 1500000)];   // keep the tail
  }
  if (_logView) {
    BOOL atEnd = NSMaxY(_logView.visibleRect) >= NSMaxY(_logView.bounds) - 20;
    [_logView.textStorage appendAttributedString:[[NSAttributedString alloc] initWithString:s attributes:@{
      NSFontAttributeName: [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular], NSForegroundColorAttributeName: NSColor.textColor }]];
    if (atEnd) {
      [_logView scrollToEndOfDocument:nil];
    }
  }
}
- (NSString *)output {
  return [_log copy];
}
- (void)showLog {
  if (!_logWindow) {
    _logWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 720, 420)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    _logWindow.title = [NSString stringWithFormat:@"%@ — Log", _title];
    _logWindow.releasedWhenClosed = NO;
    NSScrollView *sv = [[NSScrollView alloc] initWithFrame:_logWindow.contentView.bounds];
    sv.hasVerticalScroller = YES;
    sv.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _logView = [[NSTextView alloc] initWithFrame:sv.bounds];
    _logView.editable = NO;
    _logView.autoresizingMask = NSViewWidthSizable;
    _logView.textContainerInset = NSMakeSize(6, 6);
    sv.documentView = _logView;
    _logWindow.contentView = sv;
    [_logView.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:_log ?: @"(this app's output goes to the terminal that launched it)\n" attributes:@{
      NSFontAttributeName: [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular], NSForegroundColorAttributeName: NSColor.textColor }]];
    [_logWindow center];
  }
  [_logWindow makeKeyAndOrderFront:nil];
  [_logView scrollToEndOfDocument:nil];
}

- (void)terminateUntold {
  if (_pid > 0 && !_exited) {
    _terminated = YES;
    kill(_pid, SIGKILL);
  }
}
- (void)terminate {
  if (_pid <= 0 || _exited) {
    return;
  }
  if (_suspended) {   // as on iOS
    [self terminateUntold];
    return;
  }
  _terminated = YES;
  mach_msg_header_t h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof h, .msgh_remote_port = _scriptPort,
                          .msgh_id = SR_MSG_APP_TERMINATE };
  BOOL told = _sawFrame && _scriptPort && mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 100, MACH_PORT_NULL) == KERN_SUCCESS;
  if (!told) {
    kill(_pid, SIGTERM);
  }
  pid_t pid = _pid;
  __weak SRSession *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((told ? 5 : 1.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    SRSession *s = weakSelf;
    if (s && !s->_exited && s->_pid == pid) {
      kill(pid, SIGKILL);
    }
  });
}

// ---- suspension (protocol.h SR_MSG_APP_STATE, docs/system.md)
- (BOOL)runsScript {
  for (SRScriptRun *run in _scripts) {
    if (run.running) {
      return YES;
    }
  }
  return NO;
}
- (void)appWants:(uint32_t)what {
  if (what == SR_APP_EXPIRED) {
    _expired = YES;
    kill(_pid, SIGKILL);
  } else if (what == SR_APP_SUSPEND && !_terminated && !self.runsScript) {
    _suspended = YES;
    kill(_pid, SIGSTOP);
  }
}
- (void)wake {
  if (_suspended && !_exited) {
    _suspended = NO;
    kill(_pid, SIGCONT);
  }
}
- (void)leaveWindow {   // before its sheets go: that nobody is there any more is no answer to them
  if (!_windowOpen) {
    return;
  }
  _lastWatched = self.lastWatched;
  self.inspector = nil;
  [self rememberPlace];
  _windowOpen = _brought = _tookOver = NO;
  [self noteControl];
}
- (void)windowWillClose:(NSNotification *)n {
  [self leaveWindow];
  if (self.onWindowClose) {
    self.onWindowClose();
  }
}
- (void)windowDidBecomeKey:(NSNotification *)n {
  _brought = YES;
}

// ---- a person at it
- (void)used {
  _lastInput = [NSDate date];
}
- (BOOL)inControl {
  return _personal || _tookOver;
}
- (BOOL)attended {
  return _windowOpen && !_exited && self.inControl;
}
- (void)takeOver:(id)sender {
  _tookOver = _windowOpen && !_exited;
  [self noteControl];
}
- (void)giveBack:(id)sender {
  _tookOver = NO;
  [self noteControl];
}
- (void)showControl {
  SRControl control = _personal || _exited ? SRControlPlain : _tookOver ? SRControlTaken : SRControlLooking;
  if (_windowOpen && control != _window.control && control != SRControlPlain) {
    SRAnnounce(_window, _tookOver ? @"You’re in control" : @"Looking");
  }
  _window.control = control;
  _view.takesInput = self.attended;
}
- (void)noteControl {   // once its window is there: a file panel comes up in it
  [self showControl];
  if (self.attended != _attended) {
    _attended = self.attended;
    [NSNotificationCenter.defaultCenter postNotificationName:SRSessionControlDidChangeNotification object:self];
  }
}
- (void)setInspector:(SRInspector *)inspector {
  if (!inspector) {
    [_inspector detach];
  }
  _inspector = inspector;
  [inspector attachTo:_window];
  _window.inspected = inspector != nil;
}
- (void)conditions:(id)sender {
  if (self.onConditions) {
    self.onConditions();
  }
}
- (void)say:(NSString *)text {
  [_window say:text];
}
- (void)setFrameName:(NSString *)name place:(NSString *)place {
  [_window setName:name place:place];
}
- (NSMenu *)frameMenu {
  return self.menuForFrame ? self.menuForFrame() : nil;
}

- (void)screenshot:(id)sender {
  if (NSEvent.modifierFlags & NSEventModifierFlagOption) {
    [self saveScreenshot];
  } else {
    [self copyScreenshot];
  }
}
- (void)screenshotThen:(void (^)(NSData *png))done {
  [self takeScreenshot:@"public.png" scale:_contentScale ?: 1 then:^(NSData *png) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (png) {
        done(png);
      } else {
        [self->_window say:@"No picture yet"];
      }
    });
  }];
}
- (void)copyScreenshot {
  [self screenshotThen:^(NSData *png) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setData:png forType:NSPasteboardTypePNG];
    [self->_window say:@"Screenshot copied"];
  }];
}
- (void)saveScreenshot {
  NSDate *taken = [NSDate date];
  [self screenshotThen:^(NSData *png) {
    if (self->_window.attachedSheet) {
      return;
    }
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.identifier = @"Screenshot";   // the last folder is its own, not that of an app's picker
    panel.nameFieldStringValue = [NSString stringWithFormat:@"%@ %@.png", self->_title, [f stringFromDate:taken]];
    [panel beginSheetModalForWindow:self->_window completionHandler:^(NSModalResponse response) {
      NSError *error = nil;
      if (response == NSModalResponseOK && ![png writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) {
        [panel orderOut:nil];
        [[NSAlert alertWithError:error] beginSheetModalForWindow:self->_window completionHandler:nil];
      }
    }];
  }];
}
- (BOOL)watched {
  return !_exited && ((_windowOpen && _brought) || _frameObservers.count || _layerObservers.count);
}
- (NSDate *)lastWatched {
  return self.watched ? [NSDate date] : _lastWatched;
}
- (NSSize)windowWillResize:(NSWindow *)w toSize:(NSSize)size {
  return [_window constrainFrameSize:size];
}
- (NSRect)windowWillUseStandardFrame:(NSWindow *)w defaultFrame:(NSRect)frame {
  return [_window standardFrameIn:frame];
}

- (BOOL)showsFrames {
  return _windowOpen || _frameObservers.count;
}

// Frame ownership (protocol.h): once this frame has been on screen for two refresh intervals — WindowServer
// composites a committed layer change at the next refresh — every older display buffer is off screen; tell the
// sim side so it can reuse them. Without a window that is at once. Frame observers may still be reading one of them: then
// it waits for them too.
- (void)acknowledgeFrame:(uint32_t)seq replyPort:(mach_port_t)reply bits:(mach_msg_bits_t)bits {
  if (!reply || MACH_MSGH_BITS_REMOTE(bits) != MACH_MSG_TYPE_PORT_SEND_ONCE) {
    return;
  }
  double refresh = !_windowOpen ? 0 : 1.0 / (_window.screen.maximumFramesPerSecond ?: 60);
  dispatch_group_t readers = _readers;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * refresh * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    dispatch_group_notify(readers, dispatch_get_main_queue(), ^{
      sr_frame_ack_msg_t a = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0), .msgh_size = sizeof a,
                                      .msgh_remote_port = reply, .msgh_id = SR_MSG_FRAME_ACK }, .on_screen_seq = seq,
                               .watched = self.showsFrames };
      if (mach_msg(&a.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof a, 0, 0, 0, 0) != KERN_SUCCESS) {
        mach_port_deallocate(mach_task_self(), reply);
      }
    });
  });
}

// ---------------------------------------------------------------- other viewers (session.h; remote control)
- (NSSize)screenSize {
  return _contentSize;
}
- (CGFloat)screenScale {
  return _contentScale;
}
- (void)notifyFrameObserver:(void (^)(IOSurfaceRef, CGSize, dispatch_block_t))observer {
  IOSurfaceRef s = (IOSurfaceRef)CFRetain(_surface);
  CGFloat sc = _contentScale ?: 1;   // the presented content can be smaller than the display buffer
  CGSize px = CGSizeMake(MIN(IOSurfaceGetWidth(s), (size_t)lround(_contentSize.width * sc) ?: IOSurfaceGetWidth(s)),
                         MIN(IOSurfaceGetHeight(s), (size_t)lround(_contentSize.height * sc) ?: IOSurfaceGetHeight(s)));
  dispatch_group_t readers = _readers;
  dispatch_group_enter(readers);
  __block BOOL called = NO;
  observer(s, px, ^{
    if (called) {
      return;
    }
    called = YES;
    CFRelease(s);
    dispatch_group_leave(readers);
  });
}
- (id)addFrameObserver:(void (^)(IOSurfaceRef, CGSize, dispatch_block_t))observer {
  id token = [observer copy];
  [_frameObservers addObject:token];
  if (_sawFrame && _surface && !_exited) {   // the newest frame: its buffer stays as it is until a newer one is acknowledged
    dispatch_async(dispatch_get_main_queue(), ^{
      if ([self->_frameObservers indexOfObjectIdenticalTo:token] != NSNotFound && self->_surface) {
        [self notifyFrameObserver:token];
      }
    });
  }
  return token;
}
- (void)removeFrameObserver:(id)token {
  if (token) {
    _lastWatched = self.lastWatched;
    [_frameObservers removeObjectIdenticalTo:token];
  }
}
- (id)addTextStateObserver:(void (^)(BOOL, NSRect))observer {
  id token = [observer copy];
  [_textObservers addObject:token];
  observer(_textFocused, _caret);
  return token;
}
- (void)removeTextStateObserver:(id)token {
  if (token) {
    [_textObservers removeObjectIdenticalTo:token];
  }
}
- (void)sendInput:(sr_input_msg_t *)m {
  if (!_exited) {
    [_view deliver:m];
  }
}
- (void)sendText:(uint32_t)kind text:(NSString *)text selection:(NSRange)selection {
  if (!_exited) {
    [_view deliverText:kind text:text selection:selection];
  }
}

- (void)forgetUnusedSurfacesLater {
  if (_forgetting) {
    return;
  }
  _forgetting = YES;
  __weak SRSession *weakSelf = self;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    [weakSelf forgetUnusedSurfaces];
  });
}
- (void)forgetUnusedSurfaces {
  [_usedSurfaces addObject:@(IOSurfaceGetID(_surface))];
  for (NSNumber *key in _surfaces.allKeys) {
    if (![_usedSurfaces containsObject:key]) {
      [_surfaces removeObjectForKey:key];
    }
  }
  [_usedSurfaces removeAllObjects];
  _forgetting = NO;
  if (_surfaces.count > 1) {
    [self forgetUnusedSurfacesLater];
  }
}

// SIMFB_CHECK=1 (diagnostic): the sim side sends each frame's checksum at present time. Just before the window moves
// on to the next frame, re-checksum the surface it has been showing: a difference means the producer drew into that
// buffer while it was still on screen (tearing/flicker).
- (void)checkDisplayedFrame:(const sr_frame_msg_t *)f {
  static int on = -1;
  if (on < 0) {
    on = getenv("SIMFB_CHECK") != NULL;
  }
  if (!on || f->h.msgh_size < sizeof *f || !f->checksum) {
    return;
  }
  static mach_timebase_info_data_t tb;
  if (!tb.denom) {
    mach_timebase_info(&tb);
  }
  static uint64_t frames, overwritten;
  if (_shownChecksum && _surfaces[@(_shownSurfaceID)]) {
    IOSurfaceRef shown = (__bridge IOSurfaceRef)_surfaces[@(_shownSurfaceID)];
    uint32_t now = sr_surface_checksum(shown);
    double onScreenMs = (mach_absolute_time() - _shownSince) * tb.numer / tb.denom / 1e6;
    frames++;
    if (now != _shownChecksum) {
      overwritten++;
      fprintf(stderr, "[frame-check] surface %u changed while on screen (shown %.1f ms, next frame is surface %u)\n",
              _shownSurfaceID, onScreenMs, f->surface_id);
    }
    if (frames % 60 == 0) {
      fprintf(stderr, "[frame-check] %llu frames, %llu overwritten while on screen\n", frames, overwritten);
    }
  }
  _shownSurfaceID = f->surface_id;
  _shownChecksum = f->checksum;
  _shownSince = mach_absolute_time();
}

static CGContextRef bitmap(void *pixels, size_t width, size_t height, size_t rowBytes) {
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(pixels, width, height, 8, rowBytes, srgb, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst);
  CGColorSpaceRelease(srgb);
  return context;
}
static NSData *image_of(uint8_t *pixels, CGSize size, size_t rowBytes, NSString *type, double own, double scale) {
  size_t width = size.width, height = size.height, n = lround(own / scale);
  uint8_t *small = NULL;
  if (n > 1 && fabs(own / scale - n) < 0.01) {
    small = SRShrunk(pixels, width, height, rowBytes, n);
    width /= n;
    height /= n;
  } else if (scale < own) {
    CGContextRef full = bitmap(pixels, width, height, rowBytes);
    CGImageRef image = CGBitmapContextCreateImage(full);
    CGContextRelease(full);
    width = MAX(lround(width * scale / own), 1);
    height = MAX(lround(height * scale / own), 1);
    small = calloc(width * height, 4);
    CGContextRef context = bitmap(small, width, height, width * 4);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    CGImageRelease(image);
  }
  if (small) {
    pixels = small;
    rowBytes = width * 4;
  }
  NSData *data;
  if ([type isEqualToString:@"public.png"]) {
    data = SRPNG(pixels, width, height, rowBytes, scale);
  } else {
    CGContextRef context = bitmap(pixels, width, height, rowBytes);
    CGImageRef image = CGBitmapContextCreateImage(context);
    NSMutableData *encoded = [NSMutableData data];
    CGImageDestinationRef file = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)encoded, (__bridge CFStringRef)type, 1, NULL);
    CGImageDestinationAddImage(file, image, NULL);
    data = CGImageDestinationFinalize(file) ? encoded : nil;
    CFRelease(file);
    CGImageRelease(image);
    CGContextRelease(context);
  }
  free(small);
  return data;
}

- (void)takeScreenshot:(NSString *)type scale:(double)scale then:(void (^)(NSData *))done {
  if (!_sawFrame || !_surface) {
    done(nil);
    return;
  }
  double drawnAgo = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - _drawnAt) / (double)NSEC_PER_MSEC, wait = SR_UNWATCHED_INTERVAL + 10 - drawnAgo;
  if (!self.showsFrames && wait > 0) {   // the app may be holding back a newer frame
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
      [self pictureAs:type scale:scale then:done];
    });
    return;
  }
  [self pictureAs:type scale:scale then:done];
}
- (void)pictureAs:(NSString *)type scale:(double)scale then:(void (^)(NSData *))done {
  double own = _contentScale ?: 1;
  [self notifyFrameObserver:^(IOSurfaceRef surface, CGSize size, dispatch_block_t release) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSData *data = nil;
      if (IOSurfaceGetPixelFormat(surface) == 'BGRA' && IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess) {
        data = image_of(IOSurfaceGetBaseAddress(surface), size, IOSurfaceGetBytesPerRow(surface), type, own, scale);
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
      }
      release();
      done(data);
    });
  }];
}

// ---------------------------------------------------------------- what the app runs under (protocol.h SR_MSG_CONDITIONS)
- (void)readConditions:(dispatch_block_t)done {
  _asked = YES;
  [self askForConditions];
  if (!done) {
    return;
  }
  if (!_scriptPort || _suspended || _exited) {
    done();
    return;
  }
  __block BOOL called = NO;
  dispatch_block_t once = ^{
    if (!called) {
      called = YES;
      done();
    }
  };
  [_whenRead addObject:once];
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), once);
}
- (void)askForConditions {
  mach_msg_header_t h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof h, .msgh_remote_port = _scriptPort,
                          .msgh_id = SR_MSG_CONDITIONS };
  if (_asked && _scriptPort) {
    mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
  }
}
- (void)appTold:(NSDictionary *)told {
  NSDictionary *before = [_conditions copy];
  [_conditions addEntriesFromDictionary:told];
  [_conditions removeObjectForKey:@"location"];
  if (told[@"privacy"]) {
    NSArray<dispatch_block_t> *waiting = _whenRead;
    _whenRead = [NSMutableArray array];
    for (dispatch_block_t done in waiting) {
      done();
    }
  }
  if (told[@"location"] || ![before isEqual:_conditions]) {
    [NSNotificationCenter.defaultCenter postNotificationName:SRSessionConditionsDidChangeNotification object:self userInfo:told];
  }
}
- (void)shareLocationRights:(NSDictionary<NSString *, NSString *> *)rights {
  if (_conditions[@"privacy"]) {
    NSMutableDictionary *all = [_conditions[@"privacy"] mutableCopy];
    all[@"location"] = rights[@"location"];
    all[@"location-always"] = rights[@"location-always"];
    [self appTold:@{ @"privacy": all }];
  }
}

// ---------------------------------------------------------------- scripts (scriptrun.h)
- (SRScriptRun *)runScript:(NSString *)source flags:(uint32_t)flags output:(void (^)(NSString *key, NSString *text))output {
  if (_exited || !_scriptPort) {
    return nil;
  }
  [self wake];
  SRScriptRun *run = [[SRScriptRun alloc] initWithSource:source flags:flags scriptPort:_scriptPort output:output];
  [_scripts addObject:run];
  return run;
}
- (BOOL)isUsable {
  return _sawFrame && !_exited && (_scriptPort || !_takesScripts);
}
- (void)whenUsable:(dispatch_block_t)block {
  _whenUsable = _whenUsable ?: [NSMutableArray array];
  [_whenUsable addObject:[block copy]];
  [self noteUsable];
}
- (void)noteUsable {
  if (!self.usable) {
    return;
  }
  NSArray *blocks = _whenUsable;
  _whenUsable = nil;
  for (dispatch_block_t b in blocks) {
    b();
  }
}

// ---------------------------------------------------------------- the layer tree (protocol.h SR_MSG_INSPECT_*)
- (id)addLayerObserver:(void (^)(SRLayerMirror *mirror, NSDictionary *changes))observer {
  if (_exited || !_scriptPort) {
    return nil;
  }
  if (!_inspectPort && ![self startInspecting]) {
    return nil;
  }
  id token = [observer copy];
  [_layerObservers addObject:token];
  if (_mirror.batchCount) {   // already copied: the newcomer gets what is there
    SRLayerMirror *m = _mirror;
    dispatch_async(dispatch_get_main_queue(), ^{
      if ([self->_layerObservers indexOfObjectIdenticalTo:token] != NSNotFound) {
        observer(m, @{});
      }
    });
  }
  return token;
}
- (void)removeLayerObserver:(id)token {
  if (!token) {
    return;
  }
  _lastWatched = self.lastWatched;
  [_layerObservers removeObjectIdenticalTo:token];
  if (!_layerObservers.count) {
    [self stopInspecting];
  }
}
- (SRLayerMirror *)detachLayerMirror {
  SRLayerMirror *m = _mirror;
  if (m) {
    _mirror = [m clone];
  }
  return m;
}
- (SRLayerMirror *)layerMirror {
  return _mirror;
}
- (BOOL)sendInspectStart:(mach_port_t)port {
  mach_msg_header_t h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND), .msgh_size = sizeof h,
                          .msgh_remote_port = _scriptPort, .msgh_local_port = port, .msgh_id = SR_MSG_INSPECT_START };
  return mach_msg(&h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof h, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL) == KERN_SUCCESS;
}
- (BOOL)editLayer:(NSNumber *)nid key:(NSString *)key value:(id)value {
  if (_exited || !_scriptPort || !nid || !key || !self.inControl) {
    return NO;
  }
  [self used];
  NSMutableDictionary *edit = [@{ @"id": nid, @"key": key } mutableCopy];
  if (value) {
    edit[@"value"] = value;   // none: back to none (a color)
  }
  NSData *d = [NSPropertyListSerialization dataWithPropertyList:edit format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
  if (!d) {
    return NO;
  }
  sr_script_msg_t m = {0};
  m.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX;
  m.h.msgh_size = sizeof m;
  m.h.msgh_remote_port = _scriptPort;
  m.h.msgh_id = SR_MSG_INSPECT_EDIT;
  m.b.msgh_descriptor_count = 1;
  m.data.address = (void *)d.bytes;
  m.data.size = (mach_msg_size_t)d.length;
  m.data.deallocate = FALSE;
  m.data.copy = MACH_MSG_VIRTUAL_COPY;
  m.data.type = MACH_MSG_OOL_DESCRIPTOR;
  m.kind = SR_INSPECT_EDIT;
  return mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 100, MACH_PORT_NULL) == KERN_SUCCESS;
}
- (void)resyncLayers {
  if (_inspectPort && _scriptPort) {
    [self sendInspectStart:_inspectPort];
  }
}
- (BOOL)startInspecting {
  mach_port_t task = mach_task_self(), port = MACH_PORT_NULL;
  if (mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &port) != KERN_SUCCESS) {
    return NO;
  }
  // batches come once per commit; the app sends the whole tree again if this queue is ever full
  mach_port_limits_t limits = { .mpl_qlimit = MACH_PORT_QLIMIT_MAX };
  mach_port_set_attributes(task, port, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
  if (![self sendInspectStart:port]) {
    mach_port_mod_refs(task, port, MACH_PORT_RIGHT_RECEIVE, -1);
    return NO;
  }
  _inspectPort = port;
  _mirror = [SRLayerMirror new];
  if (!_layerObservers) {
    _layerObservers = [NSMutableArray array];
  }
  // decoded off the main thread, applied on it
  dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, port, 0, dispatch_queue_create("dev.simrun.inspect", DISPATCH_QUEUE_SERIAL));
  __weak SRSession *weakSelf = self;
  dispatch_source_set_event_handler(src, ^{
    union {
      sr_script_msg_t m;
      char buf[sizeof(sr_script_msg_t) + MAX_TRAILER_SIZE];
    } u;
    while (mach_msg(&u.m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof u, port, 0, MACH_PORT_NULL) == KERN_SUCCESS) {
      if (u.m.h.msgh_id != SR_MSG_INSPECT_BATCH || !(u.m.h.msgh_bits & MACH_MSGH_BITS_COMPLEX) || u.m.h.msgh_size < sizeof u.m ||
          u.m.b.msgh_descriptor_count != 1 || u.m.data.type != MACH_MSG_OOL_DESCRIPTOR) {
        mach_msg_destroy(&u.m.h);
        continue;
      }
      NSData *d = [[NSData alloc] initWithBytesNoCopy:u.m.data.address length:u.m.data.size deallocator:^(void *bytes, NSUInteger length) {
        if (length) {
          vm_deallocate(task, (vm_address_t)bytes, length);
        }
      }];
      NSDictionary *batch = [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListImmutable format:NULL error:NULL];
      if ([batch isKindOfClass:NSDictionary.class]) {
        dispatch_async(dispatch_get_main_queue(), ^{
          [weakSelf applyLayerBatch:batch fromPort:port];
        });
      }
    }
  });
  // destroying the port tells the app to stop (a dead-name notification on its side)
  dispatch_source_set_cancel_handler(src, ^{
    mach_port_mod_refs(task, port, MACH_PORT_RIGHT_RECEIVE, -1);
  });
  dispatch_resume(src);
  _inspectSource = src;
  return YES;
}
- (void)applyLayerBatch:(NSDictionary *)batch fromPort:(mach_port_t)port {
  if (port != _inspectPort || !_mirror) {
    return;   // from a stream that has since been stopped
  }
  NSDictionary *changes = [_mirror applyBatch:batch];
  SRLayerMirror *m = _mirror;
  for (void (^o)(SRLayerMirror *, NSDictionary *) in [_layerObservers copy]) {
    o(m, changes);
  }
}
- (void)stopInspecting {
  if (_inspectSource) {
    dispatch_source_cancel(_inspectSource);
  }
  _inspectSource = nil;
  _inspectPort = MACH_PORT_NULL;
  _mirror = nil;
}

// SR_MSG_HELPER
- (void)startHelper:(sr_template_launch_msg_t)m {
  NSMutableArray<NSString *> *strings = [NSMutableArray array];
  const char *start = m.strings.address, *end = start + m.strings.size;
  for (const char *s = start; s < end; s += strlen(s) + 1) {
    [strings addObject:@(s) ?: @""];
  }
  vm_deallocate(mach_task_self(), (vm_address_t)start, m.strings.size);
  void (^launch)(SRTemplate *) = ^(SRTemplate *t) {
    int fds[3];
    for (int i = 0; i < 3; i++) {
      fds[i] = fileport_makefd(m.fds[i].name);
      mach_port_deallocate(mach_task_self(), m.fds[i].name);
    }
    NSArray *argv = [strings subarrayWithRange:NSMakeRange(0, m.argc)], *env = [strings subarrayWithRange:NSMakeRange(m.argc, m.envc)];
    sr_template_app_msg_t answer = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0), .msgh_size = sizeof answer,
                                            .msgh_remote_port = m.h.msgh_remote_port, .msgh_id = SR_MSG_TEMPLATE_LAUNCHED } };
    answer.pid = [t launchArgv:argv env:env cwd:strings.lastObject session:self->_port bootstrap:m.bootstrap.name fds:fds onExit:^(int status) {}];
    mach_msg(&answer.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof answer, 0, 0, 100, 0);
    mach_port_deallocate(mach_task_self(), m.bootstrap.name);
    for (int i = 0; i < 3; i++) {
      close(fds[i]);
    }
  };
  if (self.templateForHelper) {
    self.templateForHelper([strings subarrayWithRange:NSMakeRange(0, m.argc)], [strings subarrayWithRange:NSMakeRange(m.argc, m.envc)], launch);
  } else {
    launch(nil);
  }
}

- (void)drain {
  union {
    sr_template_launch_msg_t helper;
    mach_msg_header_t h;
    sr_port_msg_t p;
    sr_frame_msg_t f;
    sr_text_state_msg_t t;
    sr_app_state_msg_t a;
    sr_script_msg_t s;
    char buf[1024];
  } m;
  while (!_exited && mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof m, _port, 0, 0) == KERN_SUCCESS) {
    switch (m.h.msgh_id) {
      case SR_MSG_HELLO:
        if (_view.inputPort) {
          mach_port_deallocate(mach_task_self(), _view.inputPort);
        }
        _view.inputPort = m.p.port.name;
        break;
      case SR_MSG_TEXT_STATE:
        if (m.h.msgh_size >= sizeof(sr_text_state_msg_t)) {
          _textFocused = m.t.focused != 0;
          _caret = NSMakeRect(m.t.x, m.t.y, m.t.width, m.t.height);
          [_view textInputFocused:_textFocused caret:_caret];
          for (void (^o)(BOOL, NSRect) in [_textObservers copy]) {
            o(_textFocused, _caret);
          }
        }
        break;
      case SR_MSG_HELPER:
        [self startHelper:m.helper];
        break;
      case SR_MSG_APP_STATE:
        [self appWants:m.a.state];
        break;
      case SR_MSG_CONDITIONS: {
        NSData *data = [NSData dataWithBytes:m.s.data.address length:m.s.data.size];
        vm_deallocate(mach_task_self(), (vm_address_t)m.s.data.address, m.s.data.size);
        NSDictionary *told = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
        if ([told isKindOfClass:NSDictionary.class]) {
          [self appTold:told];
        }
        break;
      }
      case SR_MSG_SCRIPT_HELLO:
        if (_scriptPort) {
          mach_port_deallocate(mach_task_self(), _scriptPort);
        }
        _scriptPort = m.p.port.name;
        [self askForConditions];   // one that has started itself again has forgotten
        [self noteUsable];
        break;
      case SR_MSG_SURFACE: {
        // CA rotates between up to 3 framebuffers, so this arrives on most frames: cache surfaces by id.
        IOSurfaceRef s = IOSurfaceLookupFromMachPort(m.p.port.name);
        mach_port_deallocate(mach_task_self(), m.p.port.name);
        if (!s) {
          break;
        }
        NSNumber *key = @(IOSurfaceGetID(s));
        id cached = _surfaces[key];
        if (cached) {
          CFRelease(s);
        } else {
          _surfaces[key] = (__bridge_transfer id)s;
          cached = _surfaces[key];
          [self forgetUnusedSurfacesLater];
        }
        _surface = (__bridge IOSurfaceRef)cached;
        CGFloat sc = m.p.scale > 0 ? m.p.scale : 3;
        NSSize content = NSMakeSize(m.p.w / sc, m.p.h_px / sc);
        if (!NSEqualSizes(content, _contentSize) || sc != _contentScale) {
          _contentSize = content;
          _contentScale = sc;
          _view.pointSize = content;
          _window.screenSize = content;   // keeps the screen's top-left
          _surfaceLayer.contentsScale = sc;
        }
        break;
      }
      case SR_MSG_FRAME:
        _drawnAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        [self checkDisplayedFrame:&m.f];
        if (!_sawFrame) {
          _sawFrame = YES;
          // let CA commit this frame's contents before the window appears, so it never shows black
          dispatch_async(dispatch_get_main_queue(), ^{
            [self becomeReady];
            [self noteUsable];
          });
          fprintf(stderr, "[simrund] %s (pid %d) first frame %.3f s after spawn (t=%.3f)\n", _title.UTF8String, _pid,
                  CFAbsoluteTimeGetCurrent() - _spawnTime, CFAbsoluteTimeGetCurrent() + kCFAbsoluteTimeIntervalSince1970);
        }
        {
          // show exactly the display buffer this frame was copied into (protocol.h: frame ownership)
          id named = m.h.msgh_size >= sizeof(sr_frame_msg_t) ? _surfaces[@(m.f.surface_id)] : nil;
          if (named) {
            _surface = (__bridge IOSurfaceRef)named;
            [_usedSurfaces addObject:@(m.f.surface_id)];
            _frameTime = CMTimeGetSeconds(CMClockMakeHostTimeFromSystemUnits(m.f.present_time));
          }
          // Re-setting the same IOSurface makes CA pick up the new pixels (actions are disabled on this layer).
          if (_windowOpen) {
            _surfaceLayer.contents = nil;
            _surfaceLayer.contents = (__bridge id)_surface;
          }
          for (id o in [_frameObservers copy]) {
            [self notifyFrameObserver:o];
          }
          [self acknowledgeFrame:m.f.seq replyPort:m.h.msgh_remote_port bits:m.h.msgh_bits];
        }
        break;
      default:
        mach_msg_destroy(&m.h);
    }
  }
}
@end
