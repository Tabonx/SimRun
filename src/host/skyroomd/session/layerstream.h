#pragma once
#import "session.h"

@interface SRSession (LayerStream)
// A live copy of the app's layer tree (layermirror.h, inspect.md), shared by everyone watching it: the first observer
// starts it streaming from the app, removing the last one stops it. Observers run on the main thread after each batch
// from the app has been applied, with what it changed (SRLayerMirror -applyBatch:); an observer added while the copy
// is already there is called at once with @{} (nothing new); `changes` nil means it has ended (the app went away).
// Returns a token for -removeLayerObserver:, or nil if the app can't be inspected (it has no script channel).
- (id)addLayerObserver:(void (^)(SRLayerMirror *mirror, NSDictionary *changes))observer;
- (void)removeLayerObserver:(id)token;
// The copy as it stands, given away to be kept as it is (2D and 3D in the inspector): the stream goes on into a clone of it
// (SRLayerMirror -clone), which observers get with the next batch. nil if there's no copy.
- (SRLayerMirror *)detachLayerMirror;
@property (readonly) SRLayerMirror *layerMirror;   // the live copy (nil when not streaming)
// Asks the app for its whole tree again (`skyroom inspect --check`: does the live copy match a fresh one?).
- (void)resyncLayers;
// Changes a property of one of the app's layers (protocol.h SR_MSG_INSPECT_EDIT) if inControl; the change comes back as a batch.
- (BOOL)editLayer:(NSNumber *)nid key:(NSString *)key value:(id)value;
- (void)stopInspecting;   // for every observer: the app has ended
@end
