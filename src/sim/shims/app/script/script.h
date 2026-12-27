// script.h — what the script module's parts share (see script.m for the whole picture).
#pragma once
#import <UIKit/UIKit.h>
#import "app.h"
#import <JavaScriptCore/JavaScriptCore.h>   // classes are looked up at runtime: JavaScriptCore isn't linked

#define LOG(fmt, ...) fprintf(stderr, "[script] " fmt "\n", ##__VA_ARGS__)
extern int gSRVerbose;
#define VLOG(fmt, ...) \
  do { \
    if (gSRVerbose) { \
      LOG(fmt, ##__VA_ARGS__); \
    } \
  } while (0)

// Accessibility traits UIKit doesn't name publicly.
enum { kSRTraitTextEntry = 1ull << 18, kSRTraitIsEditing = 1ull << 21, kSRTraitBackButton = 1ull << 27 };

double SRNowMS(void);

// JavaScriptCore without linking it.
BOOL SRLoadJavaScriptCore(void);
Class SRJSValueClass(void);
JSContext *SRCurrentContext(void);
NSArray<JSValue *> *SRCurrentArguments(void);
// Makes the running native function throw `msg` (an Error) in JS; returns undefined to return from it.
JSValue *SRThrow(NSString *msg);
// context.m: what a native function returns to JS. An array, a dictionary or an unknown object has to go through this.
JSValue *SRToJS(id object);

// context.m: one script from SimRun. Made on any thread; -start runs it on the main thread, -cancel: ends it from any
// thread, wherever it is, with `reason` as its exception (nil: nobody is listening any more). emit(kind, text) gets each
// console line and warning, then, with SR_SCRIPT_FLAG_SNAPSHOT, a snapshot of the screen once the UI has settled, then
// the result or exception (protocol.h SR_SCRIPT_*), once.
@interface SRScript : NSObject
- (instancetype)initWithSource:(NSString *)source flags:(uint32_t)flags emit:(void (^)(uint32_t kind, NSString *text))emit;
- (void)start;
- (void)cancel:(NSString *)reason;
- (void)answer:(NSString *)json;   // SimRun's, to SR_SCRIPT_SCREENSHOT; any thread
@end

// script.m: runs a script SimRun didn't send; its reply is its result as the text `simrun eval` prints.
void SRScriptRun(NSString *source, void (^reply)(id value, NSString *error));

// context.m: `body`, a call into JS to make later, as part of the script running now. Every callback from native code
// into a script's JS goes through this.
dispatch_block_t SRInScript(dispatch_block_t body);
// The same for calls that aren't known yet.
void (^SRScriptScope(void))(dispatch_block_t body);

// inspect.m (main thread): stream the layer tree to `host` (a send right, now ours), replacing any earlier watcher;
// its dead-name notification goes to `notify`, and is handed to SRInspectDeadName.
void SRInspectStart(mach_port_t host, mach_port_t notify);
void SRInspectDeadName(mach_port_t name);
// inspect.m (main thread): a change to a layer from SimRun's inspector (protocol.h SR_MSG_INSPECT_EDIT); why it can't be made, or nil.
NSString *SRInspectEdit(NSDictionary *edit);
// inspect.m (main thread): a layer's node, or nil if the inspector hasn't seen it.
NSNumber *SRInspectNodeOf(CALayer *layer);

// ui.m: the app's foreground window scene, and its windows back to front.
@class UIWindowScene, UIWindow;
UIWindowScene *SRActiveScene(void);
NSArray<UIWindow *> *SRWindows(void);

// axtap.m: what else can be tapped in an element merged from several: the other buttons, and what is in its middle; where
// a tap on an element goes, { x, y }, { covered: what is in the way } or { animated: true }; whether a presentation, push or dismissal is
// running (UIKit drops touches).
NSArray *SROtherParts(id element);
// The view `element` is, or is in.
UIView *SRViewOf(id element);
NSDictionary *SRTapPoint(id element);
// The part of `r`, in the screen's coordinates, that `e` lets its content show in.
CGRect SRSeenIn(id e, CGRect r);
// The view a finger at p, a scene point, touches.
UIView *SRViewTouchedAt(CGPoint p);
// Whether UIKit drops a touch on v, for an animation of v or of a view it is in.
BOOL SRDropsTouches(UIView *v);
BOOL SRTransitioning(void);

// axweb.m: the elements found in a web view (nil if its page was never asked), and asking the pages of web views with
// js/webpage.js.
@class UIView;
NSArray *SRWebElements(UIView *webView);
BOOL SRWebActs(void);   // a page is still to show what was done with one
CGRect SRWebSeen(id element);   // the part of one on the screen that nothing it scrolls in cuts off
void SRWebRefresh(NSArray<UIView *> *webViews, NSString *source, void (^done)(void));

// axremote.m: whether another process draws in this view, the elements found there, and asking it for them.
BOOL SRIsRemoteView(id element);
NSArray *SRRemoteElements(UIView *view);
void SRRemoteRefresh(UIView *view, void (^done)(void));

// ax.m: the elements of one window, for the process that shows it: { ref, name, value, id, traits, x, y, width, height }.
NSArray<NSDictionary *> *SRElementsOfWindow(UIWindow *window);

// ui.m: lifts the finger a cancelled script left on the screen.
void SRCancelTouches(void);

// The native functions the JS modules (js/*.js) are given, each part adding its own to `native`.
void SRInstallUIBindings(JSValue *native);     // ui.m: touches, keys, text, frame count, screen, view dump
void SRInstallAXBindings(JSValue *native);     // ax.m: accessibility elements, refs, scrolling into view
void SRInstallObjCBindings(JSValue *native);   // objcbridge.m: sending Objective-C messages, runtime lookups
void SRInstallSettingsBindings(JSValue *native);   // settings.m: app.set()
void SRInstallClockBindings(JSValue *native);  // clock.m: the app's clock
void SRInstallNetworkBindings(JSValue *native);   // network.m: the app's HTTP requests
void SRInstallWebBindings(JSValue *native);    // web.m: JavaScript in the app's web views

// axload.m: UIKit's accessibility support. SRAXPreloadAfterFirstFrame loads its libraries (and
// JavaScriptCore) in the background; SRAXStart turns it on (NO: it can't in this runtime, or SCRIPT_AX_FULL is set).
// SRAXNeed loads the bundles of the frameworks an object's classes come from (YES if there were any), and
// SRAXUpdateInformation applies what was loaded to the views there are. SRAXInstallCategoriesAtOnce has UIKit's bundle
// give UIKit's classes their accessibility as it loads, not a second later (NO: it can't in this runtime).
void SRAXPreloadAfterFirstFrame(void);
BOOL SRAXStart(void);
BOOL SRAXInstallCategoriesAtOnce(void);
BOOL SRAXNeed(id object);
void SRAXUpdateInformation(void);

// clock.m: `block` on the main queue in `ms` of the app's time; and once the app is launched and at rest, on a manual
// clock (else at once).
void SRScriptAfter(double ms, dispatch_block_t block);
void SRScriptAfterReal(double ms, dispatch_block_t block);   // of the Mac's time: what comes from other processes takes that
void SRScriptWhenAtRest(dispatch_block_t block);
// On a manual clock: lets the app's other threads finish what a touch or a key has set off, UIKit's event thread first
// of all, before the main thread goes on. Which of them is faster differs from run to run.
void SRScriptSettle(void);
