// inspector.h — the inspector of a run: a panel attached to the side of its window. Its keys and commands are the window's, which
// keeps the keyboard until a field in the panel is clicked.
#pragma once
#import <Cocoa/Cocoa.h>
#import "session/mirrorwindow.h"

@interface SRInspector : NSPanel
- (instancetype)initWithView:(NSView *)view title:(NSString *)title;   // as high as the view wants to be, if the screen is
@property (readonly) NSView *view;
- (void)attachTo:(SRMirrorWindow *)window;   // also from another one
// To the right of the window, else to the left. If neither side has room, the window moves or shrinks.
- (void)place;
- (void)detach;                              // the window gets the place back that it had to give up
@end

// Where a panel `width` wide goes beside a window at `window`, on a screen with `area`: its left edge, or NAN.
CGFloat SRInspectorSide(NSRect window, CGFloat width, NSRect area);
