// shell.h — what SpringBoard tells an app about the device: its scene settings and the display UIKit lays bars out for.
#pragma once
#import <Foundation/Foundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include "common.h"
#include "scenes.h"

// Asks simshell for this runtime and device, unless its answers are cached, and answers UIKit's initialization request.
SR_HIDDEN void SRShellStart(void);
// Sets the shell's part of `settings` (UIMutableApplicationSceneSettings) for a screen of `size` points (portrait).
// `inside`: it is the inner screen of a phone that folds, on its way to or from it until the app has `arrived`.
SR_HIDDEN void SRShellApplySettings(id settings, CGSize size, long orientation, BOOL statusBarHidden, SRPosture posture, BOOL inside, BOOL arrived);
