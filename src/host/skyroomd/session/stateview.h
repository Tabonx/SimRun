// stateview.h — what a run's window shows over the screen of an app that has drawn nothing yet, or has ended.
#pragma once
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
@interface SRStateView : NSView
// `code`: lines in a monospaced font. `card`: on a panel of its own, to stand out from the last picture.
- (instancetype)initWithImage:(nullable NSImage *)image title:(nullable NSString *)title text:(nullable NSString *)text code:(nullable NSString *)code
                      buttons:(nullable NSArray<NSButton *> *)buttons
                         card:(BOOL)card;
@property (readonly) NSString *summary;   // for VoiceOver
@end

NSButton *SRBlockButton(NSString *title, dispatch_block_t press);
NS_ASSUME_NONNULL_END
