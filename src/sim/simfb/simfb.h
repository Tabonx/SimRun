// Public in-process API of the fake SimFramebuffer (src/sim/simfb, sim platform).
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <stdbool.h>
#include <stdint.h>
// How many frames have been presented so far (any thread). It stays put while nothing on screen changes, which is how
// the script module tells that the UI has settled.
uint64_t SkyRoomFBFrameCount(void);
// The interface orientation the frames are drawn in (UIInterfaceOrientation). The display stays portrait, as a phone's
// does; the frames SkyRoom gets are turned upright, so its window, input and screenshots need to know nothing of it.
void SkyRoomFBSetOrientation(long orientation);
// Which display SkyRoom gets the frames of: the one inside a phone that folds or the cover. It moves until the first of them.
void SkyRoomFBUseInner(bool inner);
bool SkyRoomFBMoves(void);
// When CoreAnimation, which draws on `display`, should draw its next frame (mach_absolute_time): 0 at once, or later while
// nobody watches. Another run loop is no display: 0.
uint64_t SkyRoomFBNextFrame(CFRunLoopRef display);
// Someone watches from now on, until the host's answer to a frame says otherwise.
void SkyRoomFBWatched(void);
// CoreAnimation draws the whole display anew.
void SkyRoomFBRedraw(void);
// Whether CoreAnimation draws on this run loop.
bool SkyRoomFBDrawsOn(CFRunLoopRef loop);
