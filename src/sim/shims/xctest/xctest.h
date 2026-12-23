// xctest.h — xctest.dylib's parts (xctest.m).
#pragma once
#import <Foundation/Foundation.h>

#define SR_HIDDEN __attribute__((visibility("hidden")))
#define LOG(fmt, ...) fprintf(stderr, "[xctest] " fmt "\n", ##__VA_ARGS__)

// What `simrun test` asked for: the JSON in the file $SIMRUN_TEST names (docs/xctest.md).
SR_HIDDEN NSDictionary *SRTestPlan(void);

// One line of JSON to `simrun test`, written before this returns: what was reported survives a crash right after it.
SR_HIDDEN void SREmit(NSDictionary *event);

// Replaces +[cls sel] with `block` (which takes the class first). Aborts the run when there is no such method: this Xcode's XCTest
// isn't one xctest.dylib knows.
SR_HIDDEN void SRReplaceClassMethod(NSString *cls, SEL sel, id block);

// ide.m: the object XCTest reports to in Xcode's place (XCTMessagingChannel_RunnerToIDE).
SR_HIDDEN id SRIDEProxy(void);
SR_HIDDEN void SRIDESessionStarted(id session);

// daemon.m: testmanagerd's place (XCTMessagingChannel_RunnerToDaemon), as the connection XCTRunnerDaemonSession uses.
SR_HIDDEN id SRDaemonConnection(void);
