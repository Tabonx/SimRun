// inspector.h — the inspector of a run: a panel with tabs, attached to the side of its window. Its keys and commands are the window's,
// which keeps the keyboard until a field in the panel is clicked.
#pragma once
#import <Cocoa/Cocoa.h>
#import "session/mirrorwindow.h"

typedef NS_ENUM(NSInteger, SRInspectorTab) { SRTabConditions, SRTabLayers, SRTabData, SRTabLog };

// What a tab shows. One that scrolls by itself is as high as the run's window, the others as high as they want to be.
@interface SRInspectorTabView : NSView
@property (readonly) BOOL scrolls;
@property (nonatomic) BOOL shown;   // it is the tab that shows, in a window: only then it follows what goes on
@end
// How the tabs look.
extern const CGFloat SRInspectorMargin;
NSTextField *SRInspectorLabel(NSString *text, CGFloat size, NSColor *color);   // one line
NSTextField *SRInspectorNote(NSString *text);                                  // several
NSTextField *SRInspectorHeading(NSString *text);
NSStackView *SRInspectorLine(NSArray<NSView *> *views);                        // side by side, between the margins

@interface SRInspector : NSPanel
- (instancetype)initWithTabs:(NSArray<SRInspectorTabView *> *)tabs;   // in the order of SRInspectorTab
@property (readonly) NSArray<SRInspectorTabView *> *tabs;
@property (nonatomic) SRInspectorTab shows;    // at first the one shown last in any
@property (copy) dispatch_block_t onTab;     // another one shows
@property (copy) dispatch_block_t onTakeOver;
- (void)say:(NSString *)why looking:(BOOL)looking;   // over every tab, nil: nothing. `looking`: with Take Over
- (void)attachTo:(SRMirrorWindow *)window;   // also from another one
// To the right of the window, else to the left. If neither side has room, the window moves or shrinks.
- (void)place;
- (void)detach;                              // the window gets the place back that it had to give up
@end

// Where a panel `width` wide goes beside a window at `window`, on a screen with `area`: its left edge, or NAN.
CGFloat SRInspectorSide(NSRect window, CGFloat width, NSRect area);
