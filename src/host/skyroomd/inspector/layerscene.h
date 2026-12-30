// layerscene.h — a layer copy (layermirror.h) to look around in, as in Xcode's view debugger: straight on it is the copy itself,
// turned every layer is a plane, spread out in depth.
//
// A plane moves forward only as far as it must: one level above its superlayer's, and above every plane before it
// (in drawing order) that it overlaps; so siblings side by side share a level. Each node is a CATransformLayer (its
// geometry, so the depth survives down the tree) holding a flat plane (the layer's look, and an outline) and the
// nodes of its sublayers. A 3D tree can't be flattened, so what flattening does is done by hand: opacity is
// multiplied down the tree, and a superlayer's masksToBounds clips the planes under it (`clipsContent`).
#pragma once
#import <Cocoa/Cocoa.h>
#import <QuartzCore/QuartzCore.h>

@class SRLayerMirror;

@interface SRLayerScene : NSObject
// `mirror` stays as it is from now on.
- (instancetype)initWithMirror:(SRLayerMirror *)mirror;
// The camera, holding the scene; add it to a layer and call -layoutInSize: with that layer's size. Points are that layer's.
@property (readonly) CALayer *cameraLayer;
@property (nonatomic) CGFloat yaw, pitch;   // radians: turned about the vertical axis, then tilted
@property (nonatomic, readonly) CGFloat zoom;   // points of the view for one of the screen
@property (nonatomic) CGPoint pan;
@property (nonatomic) CGFloat spacing;      // points between levels; at first the stack is about as deep as the screen is tall
@property (nonatomic) NSInteger topLevel;   // the levels above it are hidden
@property (nonatomic) BOOL clipsContent;    // planes clipped by their superlayers' masksToBounds (default YES)
@property (nonatomic) BOOL showsWireframes; // an outline around every plane (default YES)
@property (nonatomic, copy) NSNumber *selectedNode, *hoveredNode;
@property (readonly) NSInteger levels;
- (void)layoutInSize:(CGSize)size;
- (void)turn:(BOOL)turned;   // to where one looks at it from at first, in 3D or straight on, with all of it in view
- (void)fit;
- (void)zoomTo:(CGFloat)zoom at:(CGPoint)p;   // what is at `p` stays there
- (void)lookAs:(SRLayerScene *)other;
// Changes made in `changes` animate (everything else is immediate).
- (void)animate:(void (^)(void))changes;
- (NSArray<NSNumber *> *)nodesAtPoint:(CGPoint)p;   // front to back: those that draw something there, then the clear ones
- (CGPoint)screenPointAt:(CGPoint)p ofNode:(NSNumber *)nid;   // where `p` meets the node, on the app's screen
// The scene in 3D drawn offscreen by Core Animation (CARenderer: real 3D, unlike -renderInContext:) as PNG.
+ (NSData *)PNGOfMirror:(SRLayerMirror *)mirror size:(CGSize)size;
@end
