#import "inputview.h"

// ---------------------------------------------------------------- content view: forwards mouse/keyboard to the app
// Keys go to the app as keys (SR_IN_KEY_*, the hid module), except while a text input in the app has focus
// (SR_MSG_TEXT_STATE): then they go through this view's NSTextInputContext, the Mac's input methods, and what they type
// goes to the app as text (SR_MSG_TEXT, the textinput module): commits, and marked text while composing. Keys they
// don't type with (arrows, Return, Delete, Escape: -doCommandBySelector:) and ⌘/⌃ shortcuts still go as keys.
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
// SkyRoom keeps the standard Mac keys, ⌘R, and ⌥⌘ with its letters. Every other key with ⌘ is the app's, also one that the menus
// have for SkyRoom's own windows.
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
