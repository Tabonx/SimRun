// script — app.dylib module: the iOS side of the script engine (script/platform.h), with which `skyroom eval` runs
// JavaScript in the app (scripting.md), and streams the layer tree to SkyRoom while it is being watched (inspect.md).
//
//   platform.m    starting the engine, and the messages on its port that aren't about scripts
//   ui.m          touches, keys and text through the hid module; the frame count (has the UI settled?); the view dump
//   ax.m          the accessibility elements a script sees: roles, states, visibility, refs, scrolling into view
//
// Env: SCRIPT_DISABLE (no scripts: SkyRoom is never told the script port), SCRIPT_PRELOAD (load accessibility at launch).
#import <objc/message.h>
#include "bindings.h"
#include "protocol.h"
#include "render/pace.h"
#include "scenes/scenes.h"
#include "script/platform.h"
#import "system/system.h"

void SRInstallPlatformBindings(JSValue *native) {
  SRInstallUIBindings(native);
  SRInstallAXBindings(native);
  SRInstallSettingsBindings(native);
  SRInstallNetworkBindings(native);
  SRInstallSystemBindings(native);
  SRInstallWebBindings(native, ^NSArray *{
    return SRWindows().reverseObjectEnumerator.allObjects;
  });
}

void SRRunOnMain(double ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(ms, 0) * NSEC_PER_MSEC)), dispatch_get_main_queue(), block);
}

BOOL SRHandleMessage(mach_msg_header_t *h) {
  if (SRInspectHandle(h)) {
    return YES;
  }
  if (h->msgh_id == SR_MSG_APP_TERMINATE) {   // system/
    // not the main queue: a nested run loop in one of its blocks doesn't serve it, and the app does answer
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      SRLifecycleEnding();
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    SRScenesTerminate();
    return YES;
  }
  if (h->msgh_id == SR_MSG_WATCHED) {
    SRRenderWatched();
    return YES;
  }
  if (h->msgh_id == SR_MSG_CONDITIONS) {   // system/
    SRConditionsTellPrivacy();
    return YES;
  }
  return NO;
}

NSArray<CALayer *> *SRInspectWindows(void) {
  return [SRWindows() valueForKey:@"layer"];
}
CGSize SRInspectScreen(double *scale) {
  UIWindowScene *scene = SRActiveScene();
  *scale = scene.screen.scale;
  return scene.coordinateSpace.bounds.size;
}
void SRInspectDescribe(CALayer *l, NSMutableDictionary *record) {
  UIView *view = (UIView *)l.delegate;
  if (![view isKindOfClass:UIView.class]) {
    return;
  }
  record[@"view"] = NSStringFromClass(view.class);
  SEL viewDelegate = NSSelectorFromString(@"_viewDelegate");
  id controller = [view respondsToSelector:viewDelegate] ? ((id (*)(id, SEL))objc_msgSend)(view, viewDelegate) : nil;
  record[@"viewController"] = [controller isKindOfClass:UIViewController.class] ? NSStringFromClass([controller class]) : nil;
}
BOOL SRInspectEditView(CALayer *l, NSString *key, id value, CGColorRef color) {
  UIView *view = (UIView *)l.delegate;
  if (![view isKindOfClass:UIView.class]) {
    return NO;
  }
  NSArray *pair = [value isKindOfClass:NSArray.class] && [value count] == 2 ? value : nil;
  if ([key isEqual:@"hidden"]) {
    view.hidden = [value boolValue];
  } else if ([key isEqual:@"opacity"]) {
    view.alpha = [value doubleValue];
  } else if ([key isEqual:@"backgroundColor"]) {
    view.backgroundColor = color ? [UIColor colorWithCGColor:color] : nil;
  } else if ([key isEqual:@"position"] && pair) {
    view.center = CGPointMake([pair[0] doubleValue], [pair[1] doubleValue]);
  } else if ([key isEqual:@"size"] && pair) {
    view.bounds = (CGRect){ view.bounds.origin, { MAX(0, [pair[0] doubleValue]), MAX(0, [pair[1] doubleValue]) } };
  } else {
    return NO;
  }
  return YES;
}

// Only the app does: the helper processes it spawns would say hello in its place.
void SRScriptStart(void) {
  if (!SRScriptServe(SRSessionPort())) {
    return;
  }
  SRWebTapStart();
  SRSystemOn(@"layer", ^(NSDictionary *args, SRSystemReply reply) {   // skyroom inspect --set
    reply(nil, SRInspectEdit(args));
  });
  if (getenv("SCRIPT_PRELOAD")) {
    SRPreloadAccessibility();
  }
}
