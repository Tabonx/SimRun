// hub.h — the Hub window: everything that runs on this Mac for iOS development, live (watch.h), with buttons to open and
// stop it (docs/hub.md).
#pragma once
#import <Cocoa/Cocoa.h>
#import "watch.h"

@interface SRHub : NSObject
+ (instancetype)shared;
- (instancetype)initWithWatch:(SRWatch *)watch;
- (void)show;
+ (BOOL)isOpen;                          // the shared one
@property (copy) dispatch_block_t onClose;
@property (readonly) SRWatch *watch;
@property (readonly) NSWindow *window;   // tests draw it without showing it
@property (nonatomic, copy) NSString *search;
- (void)refresh;                         // draw what `watch` says
@end
