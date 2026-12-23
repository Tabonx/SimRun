// running.h — what runs on this Mac for iOS development, whoever started it: every SimRun (each checkout and sandbox has
// its own) with its apps, and the booted simulators. For `simrun list --all` and the hub window (docs/hub.md).
//
// All of it is read from the processes themselves, so nothing needs to be registered and nothing goes stale. The
// functions block (a SimRun gets 3 s to answer): call them off the main thread.
#pragma once
#import <Foundation/Foundation.h>

// Every SimRun of this user: { pid, socket, place: its checkout or bundle, memory, apps: as `list` describes them
// (simrund_proto.h) plus memory, error?: why it didn't answer }.
NSArray<NSDictionary *> *SRRunningServers(void);
// One request to the SimRun at `socket`, and its (last) answer.
NSDictionary *SRAskServer(NSString *socket, NSDictionary *request);

// The booted simulators, those of other device sets too (test clones, Xcode's previews): { udid, set, name, runtime,
// started, memory, apps: [names], owner?, cwd? }. owner and cwd are those of a program that is using it right now.
NSArray<NSDictionary *> *SRBootedSimulators(void);
NSError *SRShutDownSimulator(NSDictionary *simulator);
NSData *SRSimulatorScreenshot(NSDictionary *simulator);   // JPEG
// The data container of app `ident` in a booted simulator (its UDID or name, or "booted"), and its app groups' by group.
NSString *SRSimulatorContainer(NSString *simulator, NSString *ident, NSDictionary<NSString *, NSString *> **groups, NSError **error);

// The program behind process `pid`: its closest ancestor (or itself) that isn't a shell or the like, e.g. "claude".
NSString *SROwnerOf(pid_t pid);
// A folder as people know it: ~ for the home directory, and the git branch checked out there.
NSString *SRDescribeFolder(NSString *path);
NSString *SRDescribeMemory(uint64_t bytes);
NSString *SRDescribeDuration(NSTimeInterval seconds);
