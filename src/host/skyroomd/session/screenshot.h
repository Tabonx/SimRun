#pragma once
#import "session.h"

@interface SRSession (Screenshot)
- (void)copyScreenshot;
- (void)saveScreenshot;                               // asks where
// The app's screen as it last presented it, or what `clip` (in points, CGRectNull: all) leaves of it, as an image of this type
// (public.png or public.jpeg), `scale` pixels a point, 0 or too many for as many as it has. `done` is called on any thread, as encoding
// takes long enough to hold up other apps, with the scale it has got, or with nil and why.
- (void)takeScreenshot:(NSString *)type scale:(double)scale clip:(CGRect)clip then:(void (^)(NSData *image, double scale, NSString *why))done;
@end
