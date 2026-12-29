#pragma once
#import "session.h"

@interface SRSession (Screenshot)
- (void)copyScreenshot;
- (void)saveScreenshot;                               // asks where
// The app's screen as it last presented it, or what `clip` (in points, CGRectNull: all) leaves of it, as an image of this type
// (public.png or public.jpeg), `scale` pixels a point. `done` is called on any thread, with nil before the first frame and for a
// clip off the screen: encoding takes long enough to hold up other apps.
- (void)takeScreenshot:(NSString *)type scale:(double)scale clip:(CGRect)clip then:(void (^)(NSData *image))done;
@end
