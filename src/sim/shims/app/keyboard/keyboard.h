// keyboard.h — the on-screen keyboard (docs/hid.md).
#pragma once
#import <UIKit/UIKit.h>
#include "common.h"

// The window UIKit keeps the keyboard and input accessory views in, above the scene and in none of its lists; nil until
// something has been there. Main thread.
SR_HIDDEN UIWindow *SRKeyboardWindow(void);
