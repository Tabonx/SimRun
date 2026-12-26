// layercanvas.h — what the inspector's Layers tab puts over the app's screen: the outline of the selected layer and, while something
// else than the live screen is looked at, a held copy of the layers or their 3D view.
#pragma once
#import <Cocoa/Cocoa.h>

@class SRLayerMirror, SRLayerScene;

@interface SRLayerCanvas : NSView
@property (nonatomic) SRLayerMirror *mirror;
@property (nonatomic) BOOL picks;            // clicks select. They do too in a copy or in 3D; else they are the app's, as is all input
@property (nonatomic) BOOL showsCopy;        // the mirror itself instead of the screen
@property (nonatomic) SRLayerScene *scene;   // instead of both, nil: none
@property (nonatomic) NSNumber *selected;    // outlined, if it isn't in 3D
@property (copy) void (^onSelect)(NSNumber *nid);
- (void)refit;                               // the layers have moved, or the screen has another size
- (void)turnScene;                           // back to where one looks at it from at first
@end
