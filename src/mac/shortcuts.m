#import "mac.h"
#include <Carbon/Carbon.h>

// The shortcuts that an app registers to have them wherever the user is. macOS doesn't hear of them (leave.m): the app gets one when a script
// presses it, with the Carbon events that macOS would send.

@interface SRShortcut : NSObject
@property (nonatomic) UInt32 code, modifiers;
@property (nonatomic) EventHotKeyID name;
@property (nonatomic) EventTargetRef target;
@property (nonatomic) EventHotKeyRef reference;
@end
@implementation SRShortcut
@end

static NSMutableArray<SRShortcut *> *gShortcuts;
static SRShortcut *gDown;

static SRShortcut *Find(UInt32 code, UInt32 modifiers) {
  @synchronized(SRShortcut.class) {
    for (SRShortcut *shortcut in gShortcuts) {
      if (shortcut.code == code && shortcut.modifiers == modifiers) {
        return shortcut;
      }
    }
  }
  return nil;
}

static OSStatus Register(UInt32 code, UInt32 modifiers, EventHotKeyID name, EventTargetRef target, OptionBits options, EventHotKeyRef *reference) {
  modifiers &= cmdKey | shiftKey | optionKey | controlKey;
  @synchronized(SRShortcut.class) {
    OSStatus status = RegisterEventHotKey(code, modifiers, name, target, options, reference);
    if (status == noErr) {
      SRShortcut *shortcut = [SRShortcut new];
      shortcut.code = code;
      shortcut.modifiers = modifiers;
      shortcut.name = name;
      shortcut.target = target;
      shortcut.reference = *reference;
      gShortcuts = gShortcuts ?: [NSMutableArray array];
      [gShortcuts addObject:shortcut];
    }
    return status;
  }
}
static OSStatus Unregister(EventHotKeyRef reference) {
  @synchronized(SRShortcut.class) {
    [gShortcuts filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(SRShortcut *shortcut, NSDictionary *bindings) {
      return shortcut.reference != reference;
    }]];
    return UnregisterEventHotKey(reference);
  }
}
SR_INTERPOSE(Register, RegisterEventHotKey)
SR_INTERPOSE(Unregister, UnregisterEventHotKey)

static BOOL Take(NSEvent *key) {
  NSEventModifierFlags flags = key.modifierFlags;
  UInt32 modifiers = (flags & NSEventModifierFlagCommand ? cmdKey : 0) | (flags & NSEventModifierFlagShift ? shiftKey : 0) |
                     (flags & NSEventModifierFlagOption ? optionKey : 0) | (flags & NSEventModifierFlagControl ? controlKey : 0);
  SRShortcut *shortcut = Find(key.keyCode, modifiers);
  BOOL down = key.type == NSEventTypeKeyDown;
  if (!shortcut || (!down && shortcut != gDown)) {   // an app can register it while it is down, as a field that records one does
    return NO;
  }
  gDown = down ? shortcut : nil;
  if (down) {   // input.m expects that nothing takes it
    SRMacNothingCame(nil);
  }
  EventRef event;
  CreateEvent(NULL, kEventClassKeyboard, down ? kEventHotKeyPressed : kEventHotKeyReleased, key.timestamp, kEventAttributeUserEvent, &event);
  EventHotKeyID name = shortcut.name;
  EventTargetRef target = shortcut.target;
  SetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, sizeof name, &name);
  SetEventParameter(event, kEventParamPostTarget, typeEventTargetRef, sizeof target, &target);
  SendEventToEventTarget(event, GetEventDispatcherTarget());
  ReleaseEvent(event);
  return YES;
}

void SRMacTakeShortcuts(void) {
  [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
    SEL sendEvent = @selector(sendEvent:);
    SRForward(NSApp.class, sendEvent, send, void (*)(id, SEL, NSEvent *), ^(NSApplication *app, NSEvent *event) {   // before the app's own, which could keep the key
      BOOL key = event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp;
      if (!key || SRMacOpenMenu() || !Take(event)) {
        send(app, sendEvent, event);
      }
    });
  }];
}
