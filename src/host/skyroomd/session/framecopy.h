// framecopy.h — copies of the frames an app presents, for a video encoder: an app gets its display buffer back at once,
// however long the encoder holds the copy (session.h, frame observers).
#pragma once
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>

@interface SRFrameCopier : NSObject   // on one thread at a time
// The top-left `size` of a BGRA surface, made even for 4:2:0; NULL if it can't be copied.
- (CVPixelBufferRef)copySurface:(IOSurfaceRef)surface size:(CGSize)size CF_RETURNS_RETAINED;
@end
