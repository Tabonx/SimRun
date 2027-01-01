// layers.h — the inspector's Layers tab: the tree of the app's views and layers, live, with the attributes of the selected one. The
// app's own screen is where one picks and sees it (layercanvas.h), or the 3D view or a held copy in its place.
#pragma once
#import "inspector.h"

@class SRSession;

// The accessibility elements at `p` as app.ax.at gives them, covered ones too, nil if the app doesn't answer, and what an agent
// is told of them.
void SRElementsAt(SRSession *session, CGPoint p, void (^done)(NSArray<NSDictionary *> *elements, NSString *text));

NSArray<NSString *> *SRLinesForAgent(NSArray<NSDictionary *> *elements);   // a line for each, or for the first ten
NSString *SRPlaceForAgent(CGRect r);

@interface SRLayersView : SRInspectorTabView
@property (copy) dispatch_block_t onCopy;
// The run's, nil: it has ended, and its last layers stay.
- (void)show:(SRSession *)session;
// The selected view for an agent, and what a person has changed by hand; nil: neither. `done` runs on the main thread, soon.
- (void)describeForAgent:(void (^)(NSString *text))done;
@end
