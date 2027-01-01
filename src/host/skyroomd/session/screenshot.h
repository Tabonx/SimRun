#pragma once
#import "session.h"
#import <IOSurface/IOSurfaceObjC.h>

@interface SRSession (Screenshot)
- (void)copyScreenshot;
- (void)saveScreenshot;                               // asks where
// The app's screen as it last presented it, or what `clip` (in points, CGRectNull: all) leaves of it, as an image of this type
// (public.png or public.jpeg), `scale` pixels a point, 0 or too many for as many as it has. `done` is called on any thread, as encoding
// takes long enough to hold up other apps, with the scale it has got, or with nil and why.
- (void)takeScreenshot:(NSString *)type scale:(double)scale clip:(CGRect)clip then:(void (^)(NSData *image, double scale, NSString *why))done;
// The windows of a macOS app as a public.jpeg of at most that many pixels' height, on the main thread: nil without `why` if none is open.
- (void)takePreview:(double)height then:(void (^)(NSData *jpeg, NSString *why))done;
- (mach_port_t)copyAppPort;                           // a send right to ask a macOS app, 0 before it has launched
@end

static const CGFloat SRBehind = 0.5;   // gray: what no window of a macOS app covers in its pictures

// What the window server has composed of the windows of a macOS app right now, nil if none is open, and where that is on the display, in
// pixels. Scale 0: a window is open, but there is no picture. NO: the app doesn't answer. Not on the main thread.
BOOL SRCopyWindows(mach_port_t app, IOSurface *__strong *windows, CGRect *where, double *scale);
