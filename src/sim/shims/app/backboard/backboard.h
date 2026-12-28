// backboard — what UIKit hears from backboardd and FrontBoard, which don't run here (docs/hid.md, docs/scenes.md). No module of
// its own: scenes starts the endpoints, hid the keyboard, and the display is interposed.
#pragma once
#include "common.h"

SR_HIDDEN void SRBackBoardEndpointStart(void);
SR_HIDDEN void SRBackBoardKeyboardStart(void);
