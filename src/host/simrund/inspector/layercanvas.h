// layercanvas.h — what the inspector's Layers tab puts over the app's screen: the outlines of the selected layer and of the one under
// the pointer and, to look around in, the layers as they were at one moment (layerscene.h). Its gestures are those of Xcode's view
// debugger.
#pragma once
#import <Cocoa/Cocoa.h>

@class SRLayerMirror, SRLayerScene;

@interface SRLayerCanvas : NSView
@property (nonatomic) SRLayerMirror *mirror;
@property (nonatomic) BOOL picks;            // over the app's screen: clicks select. Else they are the app's, as is all other input
@property (nonatomic) SRLayerScene *scene;   // instead of the app's screen, nil: none
@property (nonatomic) NSNumber *selected;    // outlined
@property (copy) void (^onSelect)(NSNumber *nid, CGPoint where);   // on the app's screen
@property (copy) dispatch_block_t onZoom;    // while it picks: it wants a scene, straight on
@property (copy) dispatch_block_t onTurn;    // from straight on into 3D
- (void)refit;                               // the layers have moved, or the screen has another size
- (void)turn:(BOOL)turned;                   // the scene, to where one looks at it from at first
- (void)zoomIn;
- (void)zoomOut;
- (void)actualSize;
- (void)fit;
@end
