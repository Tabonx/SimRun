#import "mac.h"
#import <QuartzCore/QuartzCore.h>

// A display that sleeps stops every CADisplayLink (CA::Display::DisplayTimingsControl::power_state()), and with them the animations of
// AppKit and SwiftUI: a window stays at 98 % of its size, a transition half way. The app would be stuck with what nobody meant to show,
// in a picture too. So a link that hears nothing from its display is run by a timer.

// Metal, SceneKit, SpriteKit and maps draw by a CVDisplayLink. That one runs while its display sleeps, but is made for the active displays,
// and then there are none.
static CGError ActiveDisplays(uint32_t most, CGDirectDisplayID *displays, uint32_t *count) {
  uint32_t found = 0;
  CGError error = CGGetActiveDisplayList(most, displays, &found);
  if (!error && !found) {
    error = CGGetOnlineDisplayList(most, displays, &found);
  }
  if (count) {
    *count = found;
  }
  return error;
}
SR_INTERPOSE(ActiveDisplays, CGGetActiveDisplayList)

static CFTimeInterval FrameOf(CADisplayLink *link) {
  CAFrameRateRange rate = link.preferredFrameRateRange;
  return 1 / MIN(rate.preferred ?: rate.maximum ?: 60, 60);
}
static CFTimeInterval SilenceOf(CADisplayLink *link) {
  return MAX(0.1, 3 * FrameOf(link));
}

@interface CADisplayLink (Private)
+ (CADisplayLink *)_displayLinkWithDisplay:(id)display target:(id)target selector:(SEL)selector skipsOverrides:(BOOL)skips;
@end

// The target of each link, in front of the app's own.
@interface SRTicks : NSObject
@end
@implementation SRTicks {
  @public
  id _target;
  SEL _selector;
  CFTimeInterval _heard;   // of the display, or since when it could be
  CFTimeInterval _made;    // when the last tick was made here; 0: it was the display's
}
- (void)tick:(CADisplayLink *)link {
  _heard = CACurrentMediaTime();
  _made = 0;
  [self pass:link];
}
- (void)pass:(CADisplayLink *)link {
  ((void (*)(id, SEL, id))[_target methodForSelector:_selector])(_target, _selector, link);
}
@end

static const void *kTicks = &kTicks, *kTimer = &kTimer;
static SRTicks *TicksOf(CADisplayLink *link) {
  return objc_getAssociatedObject(link, kTicks);
}

static void Run(CADisplayLink *link, CFRunLoopRef loop, CFRunLoopMode mode) {
  __weak CADisplayLink *weak = link;
  CFRunLoopTimerRef timer = (__bridge CFRunLoopTimerRef)objc_getAssociatedObject(link, kTimer);
  if (!timer) {
    timer = CFRunLoopTimerCreateWithHandler(NULL, CFAbsoluteTimeGetCurrent() + SilenceOf(link), 1e9, 0, 0, ^(CFRunLoopTimerRef t) {
      CADisplayLink *link = weak;
      SRTicks *ticks = TicksOf(link);
      if (!ticks) {
        CFRunLoopTimerInvalidate(t);
        return;
      }
      if (link.paused) {
        return;   // until setPaused:
      }
      CFTimeInterval now = CACurrentMediaTime(), silent = now - ticks->_heard;
      CFRunLoopTimerSetNextFireDate(t, CFAbsoluteTimeGetCurrent() + (silent < SilenceOf(link) ? SilenceOf(link) : FrameOf(link)));
      if (silent >= SilenceOf(link)) {
        ticks->_made = now;
        [ticks pass:link];
      }
    });
    objc_setAssociatedObject(link, kTimer, CFBridgingRelease(timer), OBJC_ASSOCIATION_RETAIN);
  }
  CFRunLoopAddTimer(loop, timer, mode);
}

static void Replace(Class class, SEL selector, id (^with)(IMP original)) {
  Method method = class_getInstanceMethod(class, selector);
  if (!method) {
    SRMacEnd([NSString stringWithFormat:@"its animations would stop with the display on this version of macOS (no %@)", NSStringFromSelector(selector)]);
  }
  method_setImplementation(method, imp_implementationWithBlock(with(method_getImplementation(method))));
}

void SRMacTick(void) {
  Class link = CADisplayLink.class;
  // what +displayLinkWithTarget:selector: and AppKit's and SwiftUI's end in
  Replace(object_getClass(link), @selector(_displayLinkWithDisplay:target:selector:skipsOverrides:), ^id(IMP original) {
    return ^CADisplayLink *(Class class, id display, id target, SEL selector, BOOL skips) {
      SRTicks *ticks = [SRTicks new];
      ticks->_target = target;
      ticks->_selector = selector;
      ticks->_heard = CACurrentMediaTime();
      CADisplayLink *link = ((CADisplayLink *(*)(Class, SEL, id, id, SEL, BOOL))original)(class, @selector(_displayLinkWithDisplay:target:selector:skipsOverrides:), display,
                                                                                         ticks, @selector(tick:), skips);
      objc_setAssociatedObject(link, kTicks, ticks, OBJC_ASSOCIATION_RETAIN);
      return link;
    };
  });
  Replace(link, @selector(addToRunLoop:forMode:), ^id(IMP original) {
    return ^(CADisplayLink *link, NSRunLoop *loop, NSRunLoopMode mode) {
      ((void (*)(id, SEL, id, id))original)(link, @selector(addToRunLoop:forMode:), loop, mode);
      if (TicksOf(link)) {
        Run(link, loop.getCFRunLoop, (__bridge CFRunLoopMode)mode);
      }
    };
  });
  Replace(link, @selector(removeFromRunLoop:forMode:), ^id(IMP original) {
    return ^(CADisplayLink *link, NSRunLoop *loop, NSRunLoopMode mode) {
      ((void (*)(id, SEL, id, id))original)(link, @selector(removeFromRunLoop:forMode:), loop, mode);
      CFRunLoopTimerRef timer = (__bridge CFRunLoopTimerRef)objc_getAssociatedObject(link, kTimer);
      if (timer) {
        CFRunLoopRemoveTimer(loop.getCFRunLoop, timer, (__bridge CFRunLoopMode)mode);
      }
    };
  });
  Replace(link, @selector(invalidate), ^id(IMP original) {
    return ^(CADisplayLink *link) {
      CFRunLoopTimerRef timer = (__bridge CFRunLoopTimerRef)objc_getAssociatedObject(link, kTimer);
      if (timer) {
        CFRunLoopTimerInvalidate(timer);
      }
      ((void (*)(id, SEL))original)(link, @selector(invalidate));
    };
  });
  Replace(link, @selector(setPaused:), ^id(IMP original) {
    return ^(CADisplayLink *link, BOOL paused) {
      BOOL resumes = !paused && link.paused;
      ((void (*)(id, SEL, BOOL))original)(link, @selector(setPaused:), paused);
      CFRunLoopTimerRef timer = (__bridge CFRunLoopTimerRef)objc_getAssociatedObject(link, kTimer);
      if (resumes && timer) {
        SRTicks *ticks = TicksOf(link);
        ticks->_heard = ticks->_made ? 0 : CACurrentMediaTime();   // a display that was silent before still is
        CFRunLoopTimerSetNextFireDate(timer, CFAbsoluteTimeGetCurrent() + (ticks->_made ? FrameOf(link) : SilenceOf(link)));
      }
    };
  });
  for (NSString *name in @[ @"timestamp", @"targetTimestamp" ]) {
    SEL getter = NSSelectorFromString(name);
    BOOL next = [name isEqual:@"targetTimestamp"];
    Replace(link, getter, ^id(IMP original) {
      return ^CFTimeInterval(CADisplayLink *link) {
        SRTicks *ticks = TicksOf(link);
        return ticks && ticks->_made ? ticks->_made + (next ? FrameOf(link) : 0) : ((CFTimeInterval (*)(id, SEL))original)(link, getter);
      };
    });
  }
}
