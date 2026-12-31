// platform.h — what the script engine takes from the platform it is linked into, on the main thread unless it says otherwise.
#pragma once
#include <dispatch/dispatch.h>
#include <mach/mach.h>
#include <objc/objc.h>

@class JSValue;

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
