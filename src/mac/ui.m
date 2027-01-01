// ui.m — what scripts learn about the app's screen beyond accessibility (native.ui): how large it is, and whether the app still draws.
#import "mac.h"
#include "script/script.h"
#import <QuartzCore/QuartzCore.h>

@interface CAContext : NSObject
+ (NSArray<CAContext *> *)allContexts;
- (CALayer *)layer;
- (uint32_t)commitId;
@end

NSArray<NSWindow *> *SRMacWindows(void) {
  CGRect around, shown;
  NSMutableArray *windows = [NSMutableArray array];
  NSArray<NSNumber *> *numbers = SRMacWindowsInFront(&around, &shown);
  for (NSNumber *number in numbers) {
    NSWindow *window = [NSApp windowWithWindowNumber:number.integerValue], *parent = window.parentWindow;
    if (parent && !SRMacIsStatusItem(parent) && ![numbers containsObject:@(parent.windowNumber)]) {   // an alert is drawn in a window of glass, which is all that is in front
      window = parent;
    }
    if (window.visible) {   // one that has just closed is still there for the window server
      [windows addObject:window];
    }
  }
  return windows;
}
CGRect SRMacBounds(void) {
  CGRect around, shown;
  SRMacWindowsInFront(&around, &shown);
  return CGRectIsNull(around) ? CGRectZero : around;
}

// An animation that the window server runs takes no more commits of the app.
static BOOL Animates(CALayer *layer) {
  if (layer.hidden || [layer.delegate isKindOfClass:NSTextInsertionIndicator.class]) {   // the text cursor blinks for as long as it is there
    return NO;
  }
  for (NSString *key in layer.animationKeys) {
    CAAnimation *a = [layer animationForKey:key];
    CFTimeInterval once = a.duration * (a.autoreverses ? 2 : 1), all = a.repeatDuration ?: once * (a.repeatCount ?: 1);
    if ([layer convertTime:CACurrentMediaTime() fromLayer:nil] < a.beginTime + all / (a.speed ?: 1)) {   // one that is over can stay
      return YES;
    }
  }
  for (CALayer *sub in layer.sublayers) {
    if (Animates(sub)) {
      return YES;
    }
  }
  return NO;
}

void SRMacInstallUI(JSValue *ui) {
  // changeCount(): grows with each change that the app has sent to the window server, and while an animation runs there. What other
  // processes draw, as those of WebKit do, isn't in it.
  ui[@"changeCount"] = ^double(void) {
    static double frames;
    double commits = 0;
    BOOL animates = NO;
    for (CAContext *context in [NSClassFromString(@"CAContext") allContexts]) {
      commits += context.commitId;
      animates = animates || Animates(context.layer);
    }
    frames += animates;
    return commits + frames;
  };
  ui[@"transitioning"] = ^BOOL(void) {
    return SRMacIsChoosing() || SRPagesAct();
  };
  // screen(): the rectangle around all windows, in which frames and pictures are
  ui[@"screen"] = ^JSValue *(void) {
    CGSize size = SRMacBounds().size;
    double scale = [[SRMacWindows() valueForKeyPath:@"@max.backingScaleFactor"] doubleValue];
    return SRToJS(@{ @"width": @(size.width), @"height": @(size.height), @"scale": @(scale) });
  };
}
