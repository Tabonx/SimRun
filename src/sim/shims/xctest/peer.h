// peer.h — messages between a UI test's runner and the app it tests, over a socket pair: dictionaries of anything that
// supports NSSecureCoding (XCTest's own objects do, they are made to cross to testmanagerd), each answered once.
#pragma once
#import <Foundation/Foundation.h>

typedef void (^SRReply)(NSDictionary *reply);

__attribute__((visibility("hidden")))
@interface SRPeer : NSObject
// `handler` gets the other end's requests, `closed` its end, both on a queue of the peer's own.
- (instancetype)initWithSocket:(int)fd handler:(void (^)(NSDictionary *request, SRReply reply))handler closed:(dispatch_block_t)closed;
// `reply` gets the answer, or { error: NSError } when the other end is gone.
- (void)send:(NSDictionary *)request reply:(SRReply)reply;
- (void)flush;   // returns once all so far is written
@end
