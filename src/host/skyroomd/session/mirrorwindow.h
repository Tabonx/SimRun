// mirrorwindow.h — a run's window: the device screen in a frame with the traffic lights, what runs in it and from where, and
// buttons. An agent's run also has a bar that says whether the person looks or is in control. With the frame hidden there is just
// the screen (and that bar), as in iPhone Mirroring, until the pointer nears its top; the screen itself never moves.
#pragma once
#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, SRControl) { SRControlPlain, SRControlLooking, SRControlTaken };   // plain: a person's run, or one that has ended

// What the frame's buttons ask of the window's delegate.
@protocol SRFrameDelegate <NSWindowDelegate>
- (void)takeOver:(id)sender;
- (void)giveBack:(id)sender;
- (void)conditions:(id)sender;   // both show or hide the inspector, this one with that tab
- (void)inspector:(id)sender;
- (void)screenshot:(id)sender;   // copies it; with Option it saves a file
- (void)mark:(id)sender;         // a place on the screen, for an agent
- (NSMenu *)frameMenu;           // the More button's
@end

@interface SRMirrorWindow : NSWindow
// `screenView` shows the device screen; `cornerRadius` is the device's screen corner radius in points.
- (instancetype)initWithScreenView:(NSView *)screenView size:(NSSize)size cornerRadius:(CGFloat)cornerRadius;
- (void)setName:(NSString *)name place:(NSString *)place;   // the title's two lines
- (void)say:(NSString *)text;                               // for a moment in place of the second
@property (nonatomic) SRControl control;
@property (nonatomic) BOOL frameHidden;
@property (nonatomic) BOOL inspected;                  // the inspector is attached
@property (nonatomic) NSSize screenSize;               // device screen size in points (keeps the screen's top-left and scale)
@property (nonatomic) CGFloat scale;                   // of the screen (keeps its top-left)
@property (readonly) NSRect screenFrame;               // the (scaled) device screen in screen coordinates
- (void)setScreenTopLeft:(NSPoint)topLeft;
- (CGFloat)maxScaleIn:(NSRect)area;                    // at which all of the window fits
@property (nonatomic, readonly, getter=isExpanded) BOOL expanded;
// Resizing keeps the screen's aspect ratio; the window delegate forwards -windowWillResize:toSize: and
// -windowWillUseStandardFrame:defaultFrame: here.
- (NSSize)constrainFrameSize:(NSSize)proposed;
- (NSRect)standardFrameIn:(NSRect)area;
@end

void SRAnnounce(NSWindow *window, NSString *text);     // to VoiceOver, if the window is the one in use

// The device screen corner radius from a device type's capabilities.plist (DeviceCornerRadius; 0 for a home-button
// iPhone); 55 if unknown.
CGFloat SRDeviceCornerRadius(NSString *capabilitiesPath);
