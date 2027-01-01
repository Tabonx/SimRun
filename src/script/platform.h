// platform.h — what the script engine takes from the platform it is linked into, on the main thread unless it says otherwise.
#pragma once
#include <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <objc/objc.h>

@class CALayer, JSValue;

// Adds the platform's native functions to `native`, which js/*.js are given: ui, ax, settings, network, system, openedURLs
// and web.
void SRInstallPlatformBindings(JSValue *native);
// Loads what the first look at the screen needs, off the main thread. Called with each script.
void SRPreloadAccessibility(void);
// A script from SkyRoom runs in the app, or no longer does. Any thread.
void SRLifecycleScriptStarted(void);
void SRLifecycleScriptEnded(void);
// Runs `block` on the main thread in `ms`, never at once. Any thread.
void SRRunOnMain(double ms, dispatch_block_t block);
// Lifts the finger a cancelled script left on the screen.
void SRCancelTouches(void);
// A message to the script port that isn't about a script (protocol.h), on the port's own queue. The rights in it are the
// platform's then; NO: it doesn't know the message, and they are released.
BOOL SRHandleMessage(mach_msg_header_t *message);

// For inspect.m: the layers of the windows, back to front; how large the screen they are on is, in points, and its pixels per point;
// what of a layer only the platform knows: its `view`, `viewController` and, of a window's, where that is on the screen; and a change
// (protocol.h SR_MSG_INSPECT_EDIT) made through the layer's view, NO if that isn't the way.
NSArray<CALayer *> *SRInspectWindows(void);
CGSize SRInspectScreen(double *scale);
void SRInspectDescribe(CALayer *layer, NSMutableDictionary *record);
BOOL SRInspectEditView(CALayer *layer, NSString *key, id value, CGColorRef color);
