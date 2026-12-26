// session.h — one running sim app inside simrund: its window, framebuffer surfaces, input port and process.
#pragma once
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurfaceRef.h>
#include <mach/mach.h>
#include "protocol.h"

@class SRSession, SRInspector, SRLayerMirror, SRScriptRun, SRStateView, SRTemplate;
typedef void (^SRSessionExitHandler)(SRSession *session, int waitStatus);
typedef NS_ENUM(NSInteger, SROpening) { SROpeningNone, SROpeningBehind, SROpeningFront };   // behind the window in front, or with the focus

extern NSNotificationName const SRSessionControlDidChangeNotification;   // of `attended`
extern NSNotificationName const SRSessionConditionsDidChangeNotification;   // userInfo: what the app has told, as in protocol.h
#define SRFrameHidden @"SRFrameHidden"   // the user default: windows show their frame only under the pointer

@interface SRSession : NSObject <NSWindowDelegate>
@property (readonly) pid_t pid;
@property (readonly) NSString *title;
@property (copy) SRSessionExitHandler onExit;
// `ready` becomes YES, the window opens and onReady runs once the app presents its first frame. If that takes more than 5 s the
// window opens before it, with the view that `whileStarting` makes.
@property (readonly, getter=isReady) BOOL ready;
@property (copy) void (^onReady)(SRSession *session);
@property (copy) SRStateView *(^whileStarting)(void);
// Calls `launch` with a template for a helper process that the app wants, or nil; the app then starts it itself.
@property (copy) void (^templateForHelper)(NSArray<NSString *> *argv, NSArray<NSString *> *env, void (^launch)(SRTemplate *t));
@property (copy) NSString *appPath;           // the .app this session runs (nil for bare binaries)

// ---- its window. The app doesn't need one: it renders, and screenshots, scripts and inspection work as usual.
@property (readonly) NSWindow *window;
@property (readonly) BOOL windowOpen;                 // minimized too
@property SROpening opening;                          // how it opens with the first frame. Set before -spawnArgv:…, as the next two
@property SRSession *predecessor;                     // the run that this one starts again: if its window is still open, this one's takes its place
@property BOOL personal;                              // a person's run, not an agent's
@property (copy) NSString *placeName;                 // windows with the same one open where the last of them was, and at its scale
@property (readonly) BOOL canOpenWindow;              // it is ready, or late
- (void)openWindow:(SROpening)how;                    // once it can; one that is open doesn't move for SROpeningBehind
- (void)closeWindow;
@property (copy) dispatch_block_t onWindowClose;      // the app goes on
// It stays open after the app's end if that failed (a crash, an exit status) without -terminate, or if this is YES
// because the app is about to be started again.
@property BOOL keepsWindow;
- (void)showState:(SRStateView *)view;                // over the dimmed last picture; nil: none
@property (readonly) SRStateView *stateView;
- (void)setFrameName:(NSString *)name place:(NSString *)place;
@property (copy) NSMenu *(^menuForFrame)(void);
@property (copy) dispatch_block_t onConditions;       // the frame's button
@property (nonatomic) SRInspector *inspector;         // attached to the window, and to that of the run that takes its place
- (void)say:(NSString *)text;                         // in the frame, for a moment
- (void)copyScreenshot;
- (void)saveScreenshot;                               // asks where

// ---- a person at it, here or in a browser (remote control). Watching is no use, and none of it is the app's own business.
// A person's run always is in their control, an agent's from -takeOver: to -giveBack: or until its window closes. Else its window is
// only for looking. Input from elsewhere (-sendInput:) isn't held back.
@property (readonly) BOOL inControl;
@property (readonly) BOOL attended;                   // and the window is open, so the app can ask them something
- (void)takeOver:(id)sender;
- (void)giveBack:(id)sender;                          // lets go of the keys, touches and gestures held in the window
@property (readonly) NSDate *lastInput;               // their last click or key, nil before the first
- (void)used;                                         // they did something with it in another way
@property (readonly) BOOL watched;                    // they have its window, its layers or its screen elsewhere before them
@property (readonly) NSDate *lastWatched;             // nil: never

// Creates the window and the session port (what the app finds in mach_ports_lookup()[0]: frames + its input port).
// `screenSize` (points) and `cornerRadius` are the simulated device's screen; the window follows the size of the frames
// the app presents.
- (instancetype)initWithTitle:(NSString *)title screenSize:(NSSize)screenSize cornerRadius:(CGFloat)cornerRadius;
// Starts `argv[0]` with `env`, bootstrap port `bootstrap` (a simns namespace), stdio `fds` (-1 = inherit), working dir `cwd`:
// as a fork of `launchTemplate` if that is given and can.
- (BOOL)spawnArgv:(NSArray<NSString *> *)argv env:(NSArray<NSString *> *)env cwd:(NSString *)cwd
        bootstrap:(mach_port_t)bootstrap fds:(const int[3])fds from:(SRTemplate *)launchTemplate error:(NSString **)error;
@property (readonly) BOOL runsScript;
@property (readonly) BOOL terminated;     // -terminate or -terminateUntold was called: the app's end is no crash
@property (readonly) NSString *output;   // what -captureOutputFrom: collected (its tail); nil if it doesn't
- (void)terminate;   // end the app (client went away / Quit App)
- (void)terminateUntold;   // at once, as iOS ends a suspended app and XCTest one under test
// Stopped in the background, as iOS suspends apps: every script and command that needs it running wakes it first.
@property (readonly, getter=isSuspended) BOOL suspended;
@property (readonly) BOOL expired;   // ended because its background time was up
- (void)wake;
// What the app runs under, as it has told so far (protocol.h SR_MSG_CONDITIONS), but for the location, which isn't the app's own.
@property (readonly) NSDictionary<NSString *, id> *conditions;
// Has the app tell its permissions too. `done` (may be nil) runs once it has, or soon if it doesn't: it is suspended, busy or gone.
- (void)readConditions:(dispatch_block_t)done;
- (void)shareLocationRights:(NSDictionary<NSString *, NSString *> *)rights;   // of the same app in another profile: locationd keeps one
// Collect the app's stdout/stderr from `fd` (read end of a pipe; the session owns it) into the log window and
// ~/Library/Logs/SimRun/<title>.log. Used for apps launched from the launcher (no terminal).
- (void)captureOutputFrom:(int)fd;
@property (readonly) NSString *logPath;   // that file; nil if the output isn't collected
- (void)showLog;
// The app's screen as it last presented it, as an image of this type (public.png or public.jpeg), `scale` pixels a point.
// `done` is called on any thread, with nil before the first frame: encoding takes long enough to hold up other apps.
- (void)takeScreenshot:(NSString *)type scale:(double)scale then:(void (^)(NSData *image))done;
@property (readonly) BOOL takesScripts;   // it wasn't launched with SCRIPT_DISABLE
// Runs a JavaScript `source` in the app (scriptrun.h); nil if the app can't run scripts: it isn't running, it hasn't
// started its script channel yet, or it was launched with SCRIPT_DISABLE.
- (SRScriptRun *)runScript:(NSString *)source flags:(uint32_t)flags output:(void (^)(NSString *key, NSString *text))output;
// The app has drawn its first frame and (unless launched with SCRIPT_DISABLE) takes scripts. The block runs once, on
// the main thread, as soon as that is so; never if the app exits first.
@property (readonly, getter=isUsable) BOOL usable;
- (void)whenUsable:(dispatch_block_t)block;

// A live copy of the app's layer tree (layermirror.h, inspect.md), shared by everyone watching it: the first observer
// starts it streaming from the app, removing the last one stops it. Observers run on the main thread after each batch
// from the app has been applied, with what it changed (SRLayerMirror -applyBatch:); an observer added while the copy
// is already there is called at once with @{} (nothing new); `changes` nil means it has ended (the app went away).
// Returns a token for -removeLayerObserver:, or nil if the app can't be inspected (it has no script channel).
- (id)addLayerObserver:(void (^)(SRLayerMirror *mirror, NSDictionary *changes))observer;
- (void)removeLayerObserver:(id)token;
// The copy as it stands, given away to be kept as it is (a frozen layer window): the stream goes on into a clone of it
// (SRLayerMirror -clone), which observers get with the next batch. nil if there's no copy.
- (SRLayerMirror *)detachLayerMirror;
@property (readonly) SRLayerMirror *layerMirror;   // the live copy (nil when not streaming)
// Asks the app for its whole tree again (`simrun inspect --check`: does the live copy match a fresh one?).
- (void)resyncLayers;
// Changes a property of one of the app's layers (protocol.h SR_MSG_INSPECT_EDIT) if inControl; the change comes back as a batch.
- (BOOL)editLayer:(NSNumber *)nid key:(NSString *)key value:(id)value;

// ---- for viewers other than the window (remote control, remote.md)
// The app's screen as it last presented it: its size in points and its scale (zero before the first frame).
@property (readonly) NSSize screenSize;
@property (readonly) CGFloat screenScale;
// Observers of the frames the app presents, called on the main thread with the display buffer and the size of the
// content in it (its top-left `pixelSize`). The surface may be read until `done` is called, which the observer must
// do exactly once, from any thread: the app reuses a buffer only once every reader of it is done (protocol.h, frame
// ownership). One added after the first frame is called at once with the frame on screen.
- (id)addFrameObserver:(void (^)(IOSurfaceRef surface, CGSize pixelSize, dispatch_block_t done))observer;
- (void)removeFrameObserver:(id)token;
@property (readonly) uint64_t drawnAt;   // when its newest frame came: CLOCK_UPTIME_RAW ns, 0 before the first
@property (readonly) double frameTime;   // when the app presented the newest frame: seconds on its own clock (docs/determinism.md)
// Observers of the app's focused text input (SR_MSG_TEXT_STATE): whether one has keyboard focus, and where its
// marked text or caret is in points (empty: not known). Main thread; called at once with the current state.
- (id)addTextStateObserver:(void (^)(BOOL focused, NSRect caret))observer;
- (void)removeTextStateObserver:(id)token;
// Input to the app from a viewer, as the window sends its own: an SR_MSG_INPUT (`m`'s header is filled in) and an SR_MSG_TEXT.
- (void)sendInput:(sr_input_msg_t *)m;
- (void)sendText:(uint32_t)kind text:(NSString *)text selection:(NSRange)selection;
@end
