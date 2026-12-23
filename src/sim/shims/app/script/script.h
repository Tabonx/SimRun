// script.h — what the script module's parts share (see script.m for the whole picture).
#pragma once
#import <Foundation/Foundation.h>
#import <JavaScriptCore/JavaScriptCore.h>   // classes are looked up at runtime: JavaScriptCore isn't linked

#define LOG(fmt, ...) fprintf(stderr, "[script] " fmt "\n", ##__VA_ARGS__)
extern int gSRVerbose;
#define VLOG(fmt, ...) \
  do { \
    if (gSRVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

double SRNowMS(void);

// JavaScriptCore without linking it.
Class SRJSValueClass(void);
JSContext *SRCurrentContext(void);
NSArray<JSValue *> *SRCurrentArguments(void);
// Makes the running native function throw `msg` (an Error) in JS; returns undefined to return from it.
JSValue *SRThrow(NSString *msg);

// context.m: one script from SimRun. Made on any thread; -start runs it on the main thread, -cancel: ends it from any
// thread, wherever it is, with `reason` as its exception (nil: nobody is listening any more). emit(kind, text) gets each
// console line and warning, then, with SR_SCRIPT_FLAG_SNAPSHOT, a snapshot of the screen once the UI has settled, then
// the result or exception (protocol.h SR_SCRIPT_*), once.
@interface SRScript : NSObject
- (instancetype)initWithSource:(NSString *)source flags:(uint32_t)flags emit:(void (^)(uint32_t kind, NSString *text))emit;
- (void)start;
- (void)cancel:(NSString *)reason;
@end

// context.m: `body`, a call into JS to make later, as part of the script running now. Every callback from native code
// into a script's JS goes through this.
dispatch_block_t SRInScript(dispatch_block_t body);

// inspect.m (main thread): stream the layer tree to `host` (a send right, now ours), replacing any earlier watcher;
// its dead-name notification goes to `notify`, and is handed to SRInspectDeadName.
void SRInspectStart(mach_port_t host, mach_port_t notify);
void SRInspectDeadName(mach_port_t name);
// inspect.m (main thread): a change to a layer from SimRun's inspector (protocol.h SR_MSG_INSPECT_EDIT).
void SRInspectEdit(NSDictionary *edit);

// ui.m: the app's foreground window scene, and its windows back to front.
@class UIWindowScene, UIWindow;
UIWindowScene *SRActiveScene(void);
NSArray<UIWindow *> *SRWindows(void);

// ui.m: lifts the finger a cancelled script left on the screen.
void SRCancelTouches(void);

// The native functions the JS modules (js/*.js) are given, each part adding its own to `native`.
void SRInstallUIBindings(JSValue *native);     // ui.m: touches, keys, text, frame count, screen, view dump
void SRInstallAXBindings(JSValue *native);     // ax.m: accessibility elements, refs, scrolling into view
void SRInstallObjCBindings(JSValue *native);   // objcbridge.m: sending Objective-C messages, runtime lookups
void SRInstallClockBindings(JSValue *native);  // clock.m: the app's clock
void SRInstallNetworkBindings(JSValue *native);   // network.m: the app's HTTP requests

// clock.m: `block` on the main queue in `ms` of the app's time; and once the app is launched and at rest, on a manual
// clock (else at once).
void SRScriptAfter(double ms, dispatch_block_t block);
void SRScriptWhenAtRest(dispatch_block_t block);
// On a manual clock: lets the app's other threads finish what a touch or a key has set off, UIKit's event thread first
// of all, before the main thread goes on. Which of them is faster differs from run to run.
void SRScriptSettle(void);
