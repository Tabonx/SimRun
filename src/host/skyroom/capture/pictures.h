// pictures.h — what `skyroom capture` does with its pictures: comparing two of them, and a sheet of many.
#pragma once
#import <Foundation/Foundation.h>

enum { kDiffGap = 20 };

// Where `after` differs from `before`, as `skyroom diff` (--exact) sees it. nil: nowhere. Then `diff` gets both, and after with the
// changes marked.
NSString *PictureDifference(NSString *before, NSString *after, NSString *diff, BOOL exact);

enum { kSheetSide = 2000 };   // pixels at most: what a model sees without scaling it down

// Draws the pictures, each { path, label, clip: a part of it, as an NSValue }, into as few sheets as they fit, <path>.png or
// <path>-1.png and so on, `columns` in a row at most. Each is `height` pixels high, 0: smaller if it is large. Returns their
// paths; nil if they can't be written.
NSArray<NSString *> *WriteSheets(NSArray<NSDictionary *> *pictures, NSUInteger columns, double height, NSString *path);
