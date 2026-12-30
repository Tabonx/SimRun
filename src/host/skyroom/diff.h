// diff.h — comparing two screenshots, for `skyroom diff` and `skyroom capture` (docs/reference.md).
#pragma once
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

// { regions, carets }, as `skyroom diff --json` has them, and `marked`: a CGImage of `after`, dimmed, with the changes in
// red. Or { error }. `ignore`: x,y,width,height in points.
NSDictionary *SRDifference(NSString *before, NSString *after, BOOL exact, NSArray<NSString *> *ignore);
NSString *SRPlace(NSDictionary *region);   // "16,120 343x44"
BOOL SRReadArea(NSString *text, CGRect *area);   // "x,y,width,height"
BOOL SRWriteImage(CGImageRef image, NSString *path);
