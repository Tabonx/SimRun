// http.h — the app's HTTP requests (URLSession): recorded, answered from a recording or by a script, slowed down or
// failed (docs/determinism.md). http.m has the requests, recording.m the file.
#pragma once
#import <Foundation/Foundation.h>
#import "common.h"

SR_HIDDEN extern int gSRNetworkVerbose;

// ---------------------------------------------------------------- http.m, for scripts (script/network.m)
@interface SRNetworkConditions : NSObject
@property BOOL offline;
@property double latency;          // s before each response
@property double bytesPerSecond;   // of each response; 0: as fast as it comes
@end
SR_HIDDEN SRNetworkConditions *SRNetworkGetConditions(void);
SR_HIDDEN void SRNetworkSetConditions(SRNetworkConditions *conditions);
SR_HIDDEN void SRNetworkSetOffline(BOOL offline);   // offline.m: for all but the requests http.m answers
SR_HIDDEN NSArray<NSString *> *SRNetworkPeers(void);   // offline.m: "address:port" of what the app's own TCP sockets connected to, 16 at most

// Asked, on the main thread, about each request while it is set: it calls `decide` once, with nil (let it go on) or
// { status, headers, body: NSData } or { error: an NSURLErrorDomain code }.
typedef void (^SRNetworkRouter)(NSURLRequest *request, void (^decide)(NSDictionary *answer));
SR_HIDDEN void SRNetworkSetRouter(SRNetworkRouter router);
// Answers as the app's own request would be without a router: from the recording, by the network or not at all, and
// redirected. On the main thread.
SR_HIDDEN void SRNetworkFetch(NSURLRequest *request, void (^done)(NSHTTPURLResponse *response, NSData *body, NSError *error));

// The requests so far, oldest first: { method, url, status | error, from: network | cache | recording | route | none, ms }.
SR_HIDDEN NSArray<NSDictionary *> *SRNetworkRequests(void);
// How many the app is waiting for: started less than 10 s ago and not finished.
SR_HIDDEN int SRNetworkInFlight(void);

// ---------------------------------------------------------------- recording.m
// A request's answer. Either `response` (with `body`) or `error`; `redirect`: the URL a 3xx response sends to.
@interface SRNetworkAnswer : NSObject
@property NSHTTPURLResponse *response;
@property NSData *body;
@property NSError *error;
@end

SR_HIDDEN BOOL SRNetworkRecords(void);
SR_HIDDEN BOOL SRNetworkReplays(void);
SR_HIDDEN BOOL SRNetworkAddsToReplay(void);
SR_HIDDEN void SRNetworkRecord(NSURLRequest *request, NSData *body, SRNetworkAnswer *answer, NSDate *start, double ms);
// The recorded answer to a request, nil if there is none. The nth such request gets the nth recorded answer, those
// after the last one the last.
SR_HIDDEN SRNetworkAnswer *SRNetworkRecorded(NSURLRequest *request, NSData *body);
