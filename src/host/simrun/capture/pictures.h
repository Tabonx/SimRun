// pictures.h — what `simrun capture` does with its pictures: comparing two of them, and a sheet of many.
#pragma once
#import <Foundation/Foundation.h>

enum { kDiffGap = 20 };

// Where `after` differs from `before`, as `simrun diff` (--exact) sees it. nil: nowhere. Then `diff` gets both, and after with the
// changes marked.
NSString *PictureDifference(NSString *before, NSString *after, NSString *diff, BOOL exact);

// Draws the pictures, each { path, label }, smaller if they are large, into as few sheets as they fit, <path>.png or <path>-1.png and so on,
// `columns` in a row at most. Returns their paths; nil if they can't be written.
NSArray<NSString *> *WriteSheets(NSArray<NSDictionary *> *pictures, NSUInteger columns, NSString *path);
