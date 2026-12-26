// remote.h — remote control (remote.md): the runs of this SimRun on a page for a phone or any browser. Over HTTP go only the page
// (Contents/Resources/remote.html) and the start of a WebRTC connection (Google's, Contents/Frameworks/WebRTC.framework), which
// carries everything else encrypted. Main thread only.
#pragma once
#import <Foundation/Foundation.h>

@class SRSession;

extern NSString *const SRRemoteEnabledKey;

// The server, whose runs the page shows. A run goes by its launch ID.
@protocol SRRemoteHost <NSObject>
- (SRSession *)sessionOf:(NSString *)launchID;       // nil: it doesn't run
- (NSString *)endOf:(NSString *)launchID;            // "Epoch crashed (SIGTRAP)."
- (NSString *)costOfEnding:(NSString *)launchID;     // what a person has to confirm first, nil: nothing
- (BOOL)canRelaunch:(NSString *)launchID;            // also one that has ended, if it was this server's
- (void)relaunch:(NSString *)launchID then:(void (^)(NSString *launched, NSString *problem))done;
- (void)switchAppearanceOf:(NSString *)launchID;     // light or dark
@end

@interface SRRemoteControl : NSObject
- (instancetype)initWithHost:(id<SRRemoteHost>)host;
// On: serving the page and its API on `port` (SIMRUN_REMOTE_PORT, default 7810) on every interface. The setting is
// kept (SRRemoteControlEnabled in SimRun's defaults), and -startIfEnabled turns it back on at launch.
@property (readonly, getter=isEnabled) BOOL enabled;
- (BOOL)setEnabled:(BOOL)on error:(NSString **)error;
- (void)startIfEnabled;
- (void)runsChanged;   // one has started or ended
// Makes a new access key: links given out until now stop working, and their viewers are disconnected.
- (void)resetAccessKey;
@property (readonly) uint16_t port;
@property (readonly) NSString *link;        // http://<this Mac>.local:<port>/#<key>
@property (readonly) NSString *localLink;   // http://localhost:<port>/#<key>
@property (readonly) NSUInteger viewerCount;
@end
