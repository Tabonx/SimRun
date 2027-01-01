// private.h — what SRSession's files share.
#pragma once
#import "session.h"
#include <mach/mach.h>

@class SRMirrorWindow;

@interface SRSession () {
  NSString *_title;
  mach_port_t _scriptPort;
  SRMirrorWindow *_window;
  IOSurfaceRef _surface;
  CGFloat _contentScale;
  BOOL _exited, _sawFrame;
  NSDate *_lastWatched;
  uint64_t _drawnAt;   // CLOCK_UPTIME_RAW ns
  NSData *_preview;    // of a macOS app
  mach_port_t _inspectPort;
  dispatch_source_t _inspectSource;        // the layer tree stream, while watched
  SRLayerMirror *_mirror;
  NSMutableArray *_layerObservers;
}
- (BOOL)showsFrames;
- (void)notifyFrameObserver:(void (^)(IOSurfaceRef surface, CGSize pixelSize, dispatch_block_t done))observer;
@end
