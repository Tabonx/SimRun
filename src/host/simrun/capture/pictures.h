// pictures.h — what `simrun capture` does with its pictures: comparing two of them, and a sheet of many.
#pragma once
#import <Foundation/Foundation.h>

// Where `after` differs from `before` (PNG files), as people see it: looked at in points, a spot that changed clearly, or a
// line or a block that changed slightly. nil: nowhere. Then `diff` gets both, and after with what changed marked.
NSString *PictureDifference(NSString *before, NSString *after, double scale, NSString *diff);

// Draws the pictures, each { path, label }, smaller, into as few sheets as they fit, <path>.png or <path>-1.png and so on,
// `columns` in a row at most. Returns their paths; nil if they can't be written.
NSArray<NSString *> *WriteSheets(NSArray<NSDictionary *> *pictures, NSUInteger columns, NSString *path);
