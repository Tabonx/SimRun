// xctest.h — xctest.dylib's parts (xctest.m).
#pragma once
#import <Foundation/Foundation.h>
#import "peer.h"
#include <objc/runtime.h>

#define SR_HIDDEN __attribute__((visibility("hidden")))
#define LOG(fmt, ...) fprintf(stderr, "[xctest] " fmt "\n", ##__VA_ARGS__)

// What `skyroom test` asked for: the JSON in the file $SKYROOM_TEST names (docs/xctest.md).
SR_HIDDEN NSDictionary *SRTestPlan(void);

// One line of JSON to `skyroom test`, written before this returns: what was reported survives a crash right after it.
SR_HIDDEN void SREmit(NSDictionary *event);

// How long the file is that holds what the process has printed, also after a test sent stderr elsewhere.
SR_HIDDEN NSNumber *SRPrinted(void);

// Replaces -[cls sel] with `block` (which takes the receiver first). Ends the run when there is no such method: this
// Xcode's XCTest isn't one xctest.dylib knows. For a class method, pass the class's class.
SR_HIDDEN void SRReplaceMethod(Class cls, SEL sel, id block);
SR_HIDDEN Method SRNeedMethod(Class cls, SEL sel, const char *types);   // ends the run when it isn't there, or takes other arguments

// What Xcode and testmanagerd say they can do (XCTCapabilities): everything, so XCTest talks to both as to its own
// Xcode's.
SR_HIDDEN id SRCapabilities(void);

// ide.m: the object XCTest reports to in Xcode's place (XCTMessagingChannel_RunnerToIDE).
SR_HIDDEN id SRIDEProxy(void);
SR_HIDDEN void SRIDESessionStarted(id session);

// daemon.m: testmanagerd's place (XCTMessagingChannel_RunnerToDaemon), as the connection XCTRunnerDaemonSession uses.
SR_HIDDEN id SRDaemonConnection(void);
SR_HIDDEN void SRCheckXCTest(void);   // that a UI test of a macOS app gets from XCTest what this knows of; ends the run if not
// UI tests: launches the app afresh, to open `url` if there is one, `done` once it is on screen or couldn't be launched.
SR_HIDDEN void SRLaunchApp(NSString *bundleID, NSString *path, NSArray *arguments, NSDictionary *environment, NSURL *url, void (^done)(NSError *));
SR_HIDDEN void SRTerminateApp(NSString *bundleID, void (^done)(NSError *));
// UI tests: the runner's session with the app under test (XCTRunnerAutomationSession).
SR_HIDDEN id SRAutomationSessionForPID(int pid);

SR_HIDDEN NSString *SRNoWindow(void);   // why the app under test had no window at the last query, if it had none

// screenshot.m: what testmanagerd would take of the portrait display, `rect` in points (CGRectNull: all of it), of an app
// whose upright picture is `png`, with the app's UIInterfaceOrientation.
SR_HIDDEN NSData *SRScreenshotOnDisplay(NSData *png, CGRect rect, double scale, NSInteger orientation);

// target.m: has iOS do something to this process (docs/system.md): background, foreground, openurl.
SR_HIDDEN void SRSystem(NSString *name, NSDictionary *args, SRReply reply);
