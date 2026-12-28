// keys.m — keys as a hardware keyboard's events, and what waits until UIKit has handled them (docs/hid.md).
#import "hook.h"
#import "internal.h"
#include <mach/mach_time.h>

extern IOHIDEventRef IOHIDEventCreateKeyboardEvent(CFAllocatorRef, uint64_t ts, uint32_t usagePage, uint32_t usage, Boolean down, uint32_t flags);
// (event, BKSHIDEventSource, options(1 = ?), displayHardwareIdentifier, contextID, systemEnvironment) -> BKSHIDEventBaseAttributes
extern void BKSHIDEventSetSimpleInfo(IOHIDEventRef, uint32_t source, int options, CFStringRef display, uint32_t contextID, Boolean systemEnv);
#define kHIDPage_KeyboardOrKeypad 0x07
static const uint64_t kKeyboardSenderID = 0x000000010000AB1EULL;   // arbitrary but stable: UIKit tracks keyboards by sender
static uint32_t kKeyboardSource = 1;

// ---------------------------------------------------------------- keyboard
// Keys, then what comes after them. A key goes through UIKit's HID event queue and is handled on a later turn of the
// run loop, but text goes in at once (the textinput module). So text sent after a key is a block given to
// SRHIDAfterKeys: it runs once UIKit has handled the keys sent before it, and keys sent after it wait for it to run. A
// key is handled once -[UIApplication _handleKeyHIDEvent:usingSyntheticEvent:] has returned for it. UIKit drops keys
// when no window has keyboard focus, so a watchdog forgets them after a second in which the main thread was free and
// none was handled (two checks in a row: the first text focus can block it for seconds).
static NSMutableArray *gKeysInFlight;   // the IOHIDEvents passed on to UIKit that it hasn't handled yet
static uint64_t gKeysHandled;           // how many of those it has handled, ever
static NSMutableArray *gAfterKeys;      // waiting, in order: blocks, and keys (usage << 1 | down) sent after one
static void SRHIDPostKeyMain(uint32_t usage, bool down);
static void SRHIDRunAfterKeysMain(void) {
  while (gAfterKeys.count) {
    id next = gAfterKeys.firstObject;
    bool isKey = [next isKindOfClass:NSNumber.class];
    if (!isKey && gKeysInFlight.count) {
      return;
    }
    [gAfterKeys removeObjectAtIndex:0];
    if (isKey) {
      SRHIDPostKeyMain([next unsignedIntValue] >> 1, [next unsignedIntValue] & 1);
    } else {
      ((dispatch_block_t)next)();
    }
  }
}
void SRHIDAfterKeys(dispatch_block_t block) {
  SRHIDOnMain(^{
    if (gHeldTouches) {
      [gHeldTouches addObject:^{
        SRHIDAfterKeys(block);
      }];
      return;
    }
    if (!gKeysInFlight) {   // not tracking keys
      block();
      return;
    }
    [gAfterKeys addObject:[block copy]];
    SRHIDRunAfterKeysMain();
  });
}
static void SRHIDKeyWatchdogMain(void) {
  static BOOL armed, stalled;
  static uint64_t before;
  if (armed) {
    return;
  }
  armed = YES;
  before = gKeysHandled;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
    armed = NO;
    if (!gKeysInFlight.count) {
      stalled = NO;
      return;
    }
    if (gKeysHandled == before && stalled) {
      VLOG("%lu keys not handled (dropped?): forgetting them", (unsigned long)gKeysInFlight.count);
      stalled = NO;
      [gKeysInFlight removeAllObjects];
      SRHIDRunAfterKeysMain();
      return;
    }
    stalled = gKeysHandled == before;
    SRHIDKeyWatchdogMain();
  });
}
typedef void (*SRHandleKeyIMP)(id, SEL, IOHIDEventRef, BOOL);
static SRHandleKeyIMP gHandleKey;
static void sr_handleKeyHIDEvent(id self, SEL _cmd, IOHIDEventRef e, BOOL synthetic) {
  gHandleKey(self, _cmd, e, synthetic);
  NSUInteger i = [gKeysInFlight indexOfObjectIdenticalTo:(__bridge id)e];
  if (i != NSNotFound) {
    [gKeysInFlight removeObjectAtIndex:i];
    gKeysHandled++;
    if (!gKeysInFlight.count && gAfterKeys.count) {
      dispatch_async(dispatch_get_main_queue(), ^{
        SRHIDRunAfterKeysMain();
      });   // outside UIKit's event handling
    }
  }
}
void SRHIDKeysStart(void) {
  if (getenv("HID_KB_SOURCE")) {
    kKeyboardSource = atoi(getenv("HID_KB_SOURCE"));
  }
  Method m = SRMethod(UIApplication.class, NSSelectorFromString(@"_handleKeyHIDEvent:usingSyntheticEvent:"), "v@:^vB");
  if (!m) {
    return;
  }
  gKeysInFlight = [NSMutableArray array];
  gAfterKeys = [NSMutableArray array];
  gHandleKey = (SRHandleKeyIMP)method_setImplementation(m, (IMP)sr_handleKeyHIDEvent);
}

static void SRHIDPostKeyMain(uint32_t usage, bool down) {
  IOHIDEventRef e = IOHIDEventCreateKeyboardEvent(kCFAllocatorDefault, mach_absolute_time(), kHIDPage_KeyboardOrKeypad, usage, down, 0);
  IOHIDEventSetSenderID(e, kKeyboardSenderID);
  // keyboard events are routed by backboardd to the keyboard-focus deferring target (the app's key window context);
  // UIKit maps the base attributes' contextID to the window (_UIEventHIDUIWindowForHIDEvent) and drops the event if none.
  UIWindowScene *ws = SRHIDScene();
  UIWindow *kw = ws.keyWindow ?: ws.windows.firstObject;
  BKSHIDEventSetSimpleInfo(e, kKeyboardSource, 0, NULL, kw ? [kw _contextId] : 0, false);
  VLOG("key usage=0x%x %s", usage, down ? "down" : "up");
  if (gKeysInFlight) {
    [gKeysInFlight addObject:(__bridge id)e];
    SRHIDKeyWatchdogMain();
  }
  [UIApplication.sharedApplication _enqueueHIDEvent:e];
  CFRelease(e);
}
static void SRHIDKeyUsageMain(uint32_t usage, bool down) {
  if (gAfterKeys.count) {
    [gAfterKeys addObject:@(usage << 1 | down)];   // behind something waiting for the keys before it
  } else {
    SRHIDPostKeyMain(usage, down);
  }
}
void SRHIDKeyUsage(uint32_t usage, bool down) {
  SRHIDOnMain(^{
    SRHIDKeyUsageMain(usage, down);
  });
}

// macOS kVK_* -> USB HID usage (page 7). 0 = unmapped.
static const uint8_t kMacToHID[128] = {
  [0x00]=0x04,[0x01]=0x16,[0x02]=0x07,[0x03]=0x09,[0x04]=0x0B,[0x05]=0x0A,[0x06]=0x1D,[0x07]=0x1B,[0x08]=0x06,[0x09]=0x19,
  [0x0A]=0x64,[0x0B]=0x05,[0x0C]=0x14,[0x0D]=0x1A,[0x0E]=0x08,[0x0F]=0x15,[0x10]=0x1C,[0x11]=0x17,[0x12]=0x1E,[0x13]=0x1F,
  [0x14]=0x20,[0x15]=0x21,[0x16]=0x23,[0x17]=0x22,[0x18]=0x2E,[0x19]=0x26,[0x1A]=0x24,[0x1B]=0x2D,[0x1C]=0x25,[0x1D]=0x27,
  [0x1E]=0x30,[0x1F]=0x12,[0x20]=0x18,[0x21]=0x2F,[0x22]=0x0C,[0x23]=0x13,[0x24]=0x28,[0x25]=0x0F,[0x26]=0x0D,[0x27]=0x34,
  [0x28]=0x0E,[0x29]=0x33,[0x2A]=0x31,[0x2B]=0x36,[0x2C]=0x38,[0x2D]=0x11,[0x2E]=0x10,[0x2F]=0x37,[0x30]=0x2B,[0x31]=0x2C,
  [0x32]=0x35,[0x33]=0x2A,[0x35]=0x29,[0x36]=0xE7,[0x37]=0xE3,[0x38]=0xE1,[0x39]=0x39,[0x3A]=0xE2,[0x3B]=0xE0,[0x3C]=0xE5,
  [0x3D]=0xE6,[0x3E]=0xE4,[0x40]=0x6C,[0x41]=0x63,[0x43]=0x55,[0x45]=0x57,[0x47]=0x53,[0x48]=0x80,[0x49]=0x81,[0x4A]=0x7F,
  [0x4B]=0x54,[0x4C]=0x58,[0x4E]=0x56,[0x4F]=0x6D,[0x50]=0x6E,[0x51]=0x67,[0x52]=0x62,[0x53]=0x59,[0x54]=0x5A,[0x55]=0x5B,
  [0x56]=0x5C,[0x57]=0x5D,[0x58]=0x5E,[0x59]=0x5F,[0x5A]=0x6F,[0x5B]=0x60,[0x5C]=0x61,[0x5D]=0x89,[0x5E]=0x87,[0x5F]=0x85,
  [0x60]=0x3E,[0x61]=0x3F,[0x62]=0x40,[0x63]=0x3C,[0x64]=0x41,[0x65]=0x42,[0x66]=0x91,[0x67]=0x44,[0x68]=0x90,[0x69]=0x68,
  [0x6A]=0x6B,[0x6B]=0x69,[0x6D]=0x43,[0x6F]=0x45,[0x71]=0x6A,[0x72]=0x75,[0x73]=0x4A,[0x74]=0x4B,[0x75]=0x4C,[0x76]=0x3D,
  [0x77]=0x4D,[0x78]=0x3B,[0x79]=0x4E,[0x7A]=0x3A,[0x7B]=0x50,[0x7C]=0x4F,[0x7D]=0x51,[0x7E]=0x52,
};
// NSEventModifierFlags bits -> left-hand modifier usages
static const struct {
  uint32_t flag;
  uint32_t usage;
} kModifiers[] = {
  { 1u << 17, 0xE1 /* shift */ }, { 1u << 18, 0xE0 /* control */ }, { 1u << 19, 0xE2 /* option */ }, { 1u << 20, 0xE3 /* command */ },
};
static uint32_t gModsDown; // NSEventModifierFlags currently pressed (synthesized)
static void SRHIDSyncModifiersMain(uint32_t flags) {
  for (size_t i = 0; i < sizeof kModifiers / sizeof *kModifiers; i++) {
    uint32_t f = kModifiers[i].flag;
    if ((flags & f) && !(gModsDown & f)) {
      SRHIDKeyUsageMain(kModifiers[i].usage, true);
      gModsDown |= f;
    }
    if (!(flags & f) && (gModsDown & f)) {
      SRHIDKeyUsageMain(kModifiers[i].usage, false);
      gModsDown &= ~f;
    }
  }
}
void SRHIDReleaseModifiers(void) {
  SRHIDOnMain(^{
    SRHIDSyncModifiersMain(0);
  });
}
void SRHIDKeyMac(uint16_t keyCode, bool down, uint32_t flags) {
  SRHIDOnMain(^{
    uint32_t usage = keyCode < 128 ? kMacToHID[keyCode] : 0;
    bool isModifierKey = usage >= 0xE0 && usage <= 0xE7;
    if (!isModifierKey) {
      SRHIDSyncModifiersMain(flags);
    }
    if (keyCode == 0x39) {
      return; // caps lock: toggled by the host, not mirrored
    }
    if (!usage) {
      VLOG("unmapped mac keyCode 0x%x", keyCode);
      return;
    }
    if (isModifierKey) {
      // flagsChanged-style input: keep gModsDown consistent with what we send
      for (size_t i = 0; i < sizeof kModifiers / sizeof *kModifiers; i++) {
        if (kModifiers[i].usage == usage || kModifiers[i].usage + 4 == usage) {
          if (down) {
            gModsDown |= kModifiers[i].flag;
          } else {
            gModsDown &= ~kModifiers[i].flag;
          }
        }
      }
    }
    SRHIDKeyUsageMain(usage, down);
  });
}
