// inspect.m — what src/script/inspect.m takes from AppKit (docs/inspect.md).
#import "mac.h"
#include "script/platform.h"
#include "script/script.h"
#import <QuartzCore/QuartzCore.h>

static NSView *TopOf(NSWindow *window) {
  NSView *view = window.contentView;
  while (view.superview) {
    view = view.superview;
  }
  return view;
}
NSArray<CALayer *> *SRInspectWindows(void) {
  NSMutableArray *layers = [NSMutableArray array];
  for (NSWindow *window in SRMacWindows().reverseObjectEnumerator) {
    CALayer *layer = TopOf(window).layer;
    [layers addObjectsFromArray:layer ? @[ layer ] : @[]];
  }
  return layers;
}
CGSize SRInspectScreen(double *scale) {
  *scale = MAX([[SRMacWindows() valueForKeyPath:@"@max.backingScaleFactor"] doubleValue], 1);
  return SRMacBounds().size;
}

void SRInspectDescribe(CALayer *l, NSMutableDictionary *record) {
  if ([record[@"contents"] isEqual:@"NSViewBackingLayerContents"]) {   // a sublayer has what the view drew
    record[@"contents"] = nil;
  }
  NSView *view = (NSView *)l.delegate;
  if (![view isKindOfClass:NSView.class] || view.layer != l) {
    return;
  }
  record[@"view"] = NSStringFromClass(view.class);
  NSViewController *controller = (NSViewController *)view.nextResponder;
  BOOL its = [controller isKindOfClass:NSViewController.class] && controller.viewLoaded && controller.view == view;
  record[@"viewController"] = its ? NSStringFromClass(controller.class) : nil;
  NSWindow *window = view.superview ? nil : view.window;
  if (window) {   // its layer knows no place on the screen, and its y goes up
    CGRect frame = window.frame, around = SRMacBounds();
    record[@"name"] = window.title.length ? window.title : nil;
    record[@"anchorPoint"] = nil;
    record[@"position"] = @[ @(NSMidX(frame) - around.origin.x), @(NSMaxY(NSScreen.screens.firstObject.frame) - NSMidY(frame) - around.origin.y) ];
    record[@"geometryFlipped"] = l.geometryFlipped ? nil : @YES;
  }
}

BOOL SRInspectEditView(CALayer *l, NSString *key, id value, CGColorRef color) {
  NSView *view = (NSView *)l.delegate;
  if (![view isKindOfClass:NSView.class] || view.layer != l) {
    return NO;
  }
  NSArray *pair = [value isKindOfClass:NSArray.class] && [value count] == 2 ? value : nil;
  CGFloat x = [pair.firstObject doubleValue], y = [pair.lastObject doubleValue];
  if (pair && !view.superview) {
    [NSException raise:NSInvalidArgumentException format:@"it is the whole window. A script moves it by its title bar and changes its size with resize()"];
  }
  if ([key isEqual:@"hidden"]) {
    view.hidden = [value boolValue];
  } else if ([key isEqual:@"opacity"]) {
    view.alphaValue = [value doubleValue];
  } else if ([key isEqual:@"position"] && pair) {
    [view setFrameOrigin:NSMakePoint(view.frame.origin.x + x - l.position.x, view.frame.origin.y + y - l.position.y)];
  } else if ([key isEqual:@"size"] && pair) {
    NSSize scale = view.bounds.size.width && view.bounds.size.height ? NSMakeSize(view.frame.size.width / view.bounds.size.width, view.frame.size.height / view.bounds.size.height) : NSMakeSize(1, 1);
    [view setFrameSize:NSMakeSize(MAX(0, x) * scale.width, MAX(0, y) * scale.height)];
  } else {
    return NO;
  }
  return YES;
}
