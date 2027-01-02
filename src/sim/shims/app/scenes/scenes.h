// scenes.h — API exported by the scenes module (in-process FrontBoard scene host). The main scene is created right after
// FBSWorkspaceInitialize. All functions are thread-safe; they hop to the FBSWorkspace queue. Sizes are in points, in
// the display's native (portrait) coordinate space; the interface orientation rotates the scene (e.g. 402x874 +
// UIInterfaceOrientationLandscapeRight -> 874x402 bounds).
#pragma once
#include <CoreGraphics/CoreGraphics.h>
#include <stdint.h>
#include <stddef.h>
#include <objc/objc.h>
#include "common.h"

// Resizes the scene. Only SRScenesSend moves it to the foreground or background.
void SRScenesUpdate(CGFloat width, CGFloat height);
SR_HIDDEN CGSize SRScenesSize(void);
SR_HIDDEN CGFloat SRScenesScale(void);
// The screen inside a phone that folds, whose SRScenesSize is the cover's; zero on other devices.
SR_HIDDEN CGSize SRScenesInnerSize(void);
typedef enum { SRPostureClosed = 1, SRPosturePartiallyOpen, SRPostureOpen } SRPosture;   // UIHingeStatus
#ifdef __OBJC__
#import <Foundation/Foundation.h>
// Moves the scene to the foreground or background, with BSActions for the app to handle (UISOpenURLAction, …); `done`
// runs once UIKit has handled them.
void SRScenesSend(BOOL foreground, NSSet *actions, dispatch_block_t done);
// Ends the app as SpringBoard does: applicationWillTerminate, then exit.
void SRScenesTerminate(void);
#endif
// Called (on the FBS workspace queue) whenever the app's scene client settings change; contextIDs are the CAContext
// ids of the scene's layers (FBSSceneClientSettings.layers), what a host renders via CALayerHost.contextId.
typedef void (*SRScenesLayersCallback)(const uint32_t *contextIDs, const double *levels, size_t count, void *ctx);
void SRScenesSetLayersCallback(SRScenesLayersCallback cb, void *ctx);
uint32_t SRScenesGetMainContextID(void);
// Called on the main queue with the scene's client settings (UIApplicationSceneClientSettings), now and whenever they
// change: what SpringBoard learns about the app's status bar and home indicator, and the scene's interface orientation
// (UIInterfaceOrientation). One handler.
void SRScenesSetClientSettingsHandler(void (^handler)(id clientSettings, long orientation));
// Main queue: the orientation (a value of the setting) that the interface has kept though the device is held in another,
// because the app doesn't support that one; "" if it has followed, or has asked for its own.
NSString *SRScenesStays(void);
// Main queue: the screen the app is on. UIScreen.mainScreen is the cover of a phone that folds, also while it is open.
@class UIScreen;
SR_HIDDEN UIScreen *SRScenesScreen(void);
// Applies the settings a scene has: appearance, contrast, orientation and posture (settings/settings.h).
void SRScenesSettingsChanged(BOOL turned);
SR_HIDDEN BOOL SRScenesChanging(void);   // UIKit has yet to handle them
// Sets an ivar that the runtime must have: without it, the app ends with a message.
SR_HIDDEN void SRSetIvar(id obj, const char *name, id value);
// render/: shows this CAContext above the scene's layers. It is in points and in the scene's orientation, as they are.
void SRRenderSetOverlay(uint32_t contextID);
// render/, main thread: the same for the keyboard's, above all of them.
void SRRenderSetKeyboard(uint32_t contextID);
// The render server (CAWindowServer), which knows whose context is at each point.
id SRRenderServer(void);
// render/, main queue: the display in use, and the orientation of the app's interface, which turns the scene on the
// portrait display and the frames of the display back upright.
void SRRenderSetScreen(BOOL inner, long interfaceOrientation);
BOOL SRRenderMoves(void);   // nothing is drawn on the display in use yet
