// Public in-process API of the fake SimFramebuffer (src/sim/simfb, sim platform).
#pragma once
#include <stdint.h>
// How many frames have been presented so far (any thread). It stays put while nothing on screen changes, which is how
// the script module tells that the UI has settled.
uint64_t SimRunFBFrameCount(void);
// The interface orientation the frames are drawn in (UIInterfaceOrientation). The display stays portrait, as a phone's
// does; the frames SimRun gets are turned upright, so its window, input and screenshots need to know nothing of it.
void SimRunFBSetOrientation(long orientation);
