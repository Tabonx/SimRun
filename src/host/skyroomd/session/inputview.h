// inputview.h — the view of a run's screen, which sends what a person does in it to the app.
#pragma once
#import <Cocoa/Cocoa.h>
#include "protocol.h"

@interface SRView : NSView <NSTextInputClient>
@property mach_port_t inputPort;
@property NSSize pointSize;   // the app's screen in points; the view may be scaled (window resized)
@property (nonatomic) BOOL takesInput;   // what a person does in this view goes to the app; turned off, it lets go of what is held
@property (copy) dispatch_block_t onInput;   // a person did something, here or elsewhere: all that is sent to the app is theirs
- (void)textInputFocused:(BOOL)focused caret:(NSRect)caret;
- (void)deliver:(sr_input_msg_t *)m;
- (void)deliverText:(uint32_t)kind text:(NSString *)text selection:(NSRange)sel;
@end
