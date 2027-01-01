// docpicker_files.h — what the document picker and the document browser share.
#pragma once
#import <Foundation/Foundation.h>
#import "common.h"

// Filename extensions of the app's own types and the dynamic ones among `types`, which the Mac doesn't know by identifier.
SR_HIDDEN NSArray<NSString *> *SRDeclaredExtensions(NSArray<NSString *> *types);
// `name` in `dir`, numbered ("name 2.ext", …) if something is there already.
SR_HIDDEN NSURL *SRUniqueURL(NSURL *dir, NSString *name);
SR_HIDDEN void SRDocBrowserStart(void);
