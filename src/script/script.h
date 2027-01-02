// script.h — what the script engine's parts share, and what a platform calls in it (see script.m for the whole picture).
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>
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
BOOL SRLoadJavaScriptCore(void);
Class SRJSValueClass(void);
JSContext *SRCurrentContext(void);
NSArray<JSValue *> *SRCurrentArguments(void);
// Makes the running native function throw `msg` (an Error) in JS; returns undefined to return from it.
JSValue *SRThrow(NSString *msg);
id SRTakeSettings(JSValue *changes, NSString *(*change)(NSDictionary<NSString *, NSString *> *));   // app.set's; `change` says what is wrong, or nil
// context.m: what a native function returns to JS. An array, a dictionary or an unknown object has to go through this.
JSValue *SRToJS(id object);

// context.m: one script from SkyRoom. Made on any thread; -start runs it on the main thread, -cancel: ends it from any
// thread, wherever it is, with `reason` as its exception (nil: nobody is listening any more). emit(kind, text) gets each
// console line and warning, then, with SR_SCRIPT_FLAG_SNAPSHOT, a snapshot of the screen once the UI has settled, then
// the result or exception (protocol.h SR_SCRIPT_*), once.
@interface SRScript : NSObject
- (instancetype)initWithSource:(NSString *)source flags:(uint32_t)flags emit:(void (^)(uint32_t kind, NSString *text))emit;
- (void)start;
- (void)cancel:(NSString *)reason;
- (BOOL)cancelRequested;
- (void)answer:(NSString *)json;   // SkyRoom's, to SR_SCRIPT_ASK; any thread
@end

// script.m: tells SkyRoom, whose port is `host`, where to send scripts, and runs them. NO without a host.
BOOL SRScriptServe(mach_port_t host);
// Before the app starts itself again: the script that did it gets its answer from the new process.
void SRScriptWillRestart(mach_port_t host);
// The data of an sr_script_msg_t, which is released in the message; nil if the message has none.
NSData *SRMessageData(mach_msg_header_t *message);

// script.m: runs a script SkyRoom didn't send; its reply is its result as the text `skyroom eval` prints.
void SRScriptRun(NSString *source, void (^reply)(id value, NSString *error));

// context.m: `body`, a call into JS to make later, as part of the script running now. Every callback from native code
// into a script's JS goes through this.
dispatch_block_t SRInScript(dispatch_block_t body);
// The same for calls that aren't known yet.
void (^SRScriptScope(void))(dispatch_block_t body);
// The script running now, and what it holds down: a finger, a button or a key. They are let go if it is cancelled meanwhile.
SRScript *SRScriptRunning(void);
void SRScriptHolds(id what, BOOL down);

// clock.m: `block` on the main thread in `ms` of the app's time; and once the app is launched and at rest, on a manual
// clock (else at once).
void SRScriptAfter(double ms, dispatch_block_t block);
void SRScriptAfterReal(double ms, dispatch_block_t block);   // of the Mac's time: what comes from other processes takes that
void SRScriptWhenAtRest(dispatch_block_t block);
BOOL SRScriptClockKeepsPace(void);   // the app's time passes like the Mac's, but for what a clock skips
// On a manual clock: lets the app's other threads finish what a touch or a key has set off, UIKit's event thread first
// of all, before the main thread goes on. Which of them is faster differs from run to run.
void SRScriptSettle(void);

// script.m: a finger or the mouse is there now, for a film (protocol.h SR_SCRIPT_POINTER). Main thread.
void SRScriptPointer(CGPoint p, BOOL down);

// refs.m: the ref of an element, which stays the same as long as the element lives; the element of a ref, nil if it is gone; `to`
// taking over the ref that `from` has, unless it has one; the ref of an element in a row of a list, another one once it is in another row,
// as lists use their elements again; and `ref`'s element going by `old` from now on, if old's element is gone.
NSString *SRRefFor(id element);
id SRElementFor(NSString *ref);
BOOL SRMoveRef(id from, id to);
NSString *SRRefInRow(id element, NSString *row);
BOOL SRAdoptRef(NSString *ref, NSString *old);
// What a list shows in one of its views, until it asks for that view to show another row in it, by the methods of its class that SRWatchReuse
// gets. It uses the same ones to fill a row anew, in the method that SRWatchRefills gets, which may be missing.
NSString *SRRowOf(id view);
void SRWatchReuse(NSString *list, NSArray<NSString *> *methods);
void SRWatchRefills(NSString *list, NSString *method);

// inspect.m: a message about the layer tree (protocol.h SR_MSG_INSPECT_*), or NO; and a change to one of its layers, on the main thread:
// why it can't be made, or nil.
BOOL SRInspectHandle(mach_msg_header_t *message);
NSString *SRInspectEdit(NSDictionary *edit);

// web.m: what js/webpage.js found on the page of a web view.
@interface SRPage : NSObject
@property NSArray *elements;   // the platform's, in the order of the page; nil: it has never answered
@property NSDictionary<NSNumber *, id> *byNumber;
@property NSDictionary *answer;
@property NSString *problem;   // why it gave no answer the last time
@end
SRPage *SRPageOf(id webView);
// Asks the pages with `source`, webpage.js; done() once they have answered or had a second for it. `element` makes the platform's element of
// one that was found, or brings `known` up to date, which it made for the same node before.
void SRAskPages(NSArray *webViews, NSString *source, id (^element)(id webView, NSDictionary *found, id known), dispatch_block_t done);
void SRActOnPage(id webView, NSNumber *number, NSString *what);   // "click" or "scroll", on what was found with that number
BOOL SRPagesAct(void);   // a page is still to show what was done on it
CGRect SRPageBox(NSDictionary *box);

// The native functions that are the same on each platform; its own are in platform.h.
void SRInstallObjCBindings(JSValue *native);   // objcbridge.m: sending Objective-C messages, runtime lookups
void SRInstallClockBindings(JSValue *native);  // clock.m: the app's clock
// web.m, for a platform to call: JavaScript in the web view in front. `views` gives the windows' views, front to back.
void SRInstallWebBindings(JSValue *native, NSArray *(^views)(void));
