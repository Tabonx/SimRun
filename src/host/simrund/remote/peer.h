// peer.h — one viewer: the WebRTC connection of its page, with a data channel for everything the two say to each other (remote.md has
// the messages) and the screen of the run that the page has open.
#pragma once
#import <Foundation/Foundation.h>
#import <WebRTC/WebRTC.h>
#import "remote.h"

@interface SRRemotePeer : NSObject
- (instancetype)initWithHost:(id<SRRemoteHost>)host factory:(RTCPeerConnectionFactory *)factory iceServers:(NSArray<RTCIceServer *> *)iceServers;
// Answers the browser's offer, which has all its candidates (no trickle ICE); so does the answer. `completion` runs on
// the main thread with the answer's SDP, or nil and why.
- (void)answerOffer:(NSString *)sdp completion:(void (^)(NSString *answer, NSString *error))completion;
@property (readonly) NSString *run;       // the launch ID of the run on its page, nil: the list
@property (readonly) BOOL inControl;      // of that run, by the rule of the windows (session.h): of a person's always, of an agent's once taken over
- (void)leaveEndedRun;
- (void)send:(NSDictionary *)message;
// All on the main thread.
@property (copy) void (^onOpen)(SRRemotePeer *peer);     // its page can be told things
@property (copy) void (^onMessage)(SRRemotePeer *peer, NSDictionary *message);   // one that isn't about the open run's screen
@property (copy) void (^onClose)(SRRemotePeer *peer);    // the connection failed or closed, or the viewer went away; once
- (void)close;
- (void)closeWithReason:(NSString *)reason;   // which the page is told, when it can
@end
