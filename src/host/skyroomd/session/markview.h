// markview.h — over the app's screen while a person marks a place on it for an agent: the screen as it was when they began, on which
// they drag a box or click an element, and a field for a note. Nothing of it gets to the app.
#pragma once
#import <Cocoa/Cocoa.h>

@interface SRMarkView : NSView
- (instancetype)initWithScreen:(NSSize)points;
// Both come a moment after it opens. The elements are as app.ax.at gives them, none if the app didn't answer.
@property (nonatomic) NSImage *picture;
@property (nonatomic) NSArray<NSDictionary *> *elements;
// Once, as soon as there is a box, the person is done and both have come; `box` in points of the app's screen. Or they gave up.
@property (copy) void (^onMark)(CGRect box, NSString *note);
@property (copy) dispatch_block_t onCancel;
@end

CGRect SRSeenFrame(NSDictionary *element);   // what one sees of it
// Those that are at least half in `box`, else the smallest one around its middle, and then `around` is YES.
NSArray<NSDictionary *> *SRElementsIn(NSArray<NSDictionary *> *elements, CGRect box, BOOL *around);
// The screen `png` with the box drawn into it.
NSData *SRMarkedPicture(NSData *png, CGRect box, NSSize points);
