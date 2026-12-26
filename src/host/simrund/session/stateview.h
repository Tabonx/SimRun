// stateview.h — what a run's window shows over the screen of an app that has drawn nothing yet, or has ended.
#pragma once
#import <Cocoa/Cocoa.h>

@interface SRStateView : NSView
// `code`: lines in a monospaced font. `card`: on a panel of its own, to stand out from the last picture.
- (instancetype)initWithImage:(NSImage *)image title:(NSString *)title text:(NSString *)text code:(NSString *)code
                      buttons:(NSArray<NSButton *> *)buttons card:(BOOL)card;
@property (readonly) NSString *summary;   // for VoiceOver
@end

NSButton *SRBlockButton(NSString *title, dispatch_block_t press);
