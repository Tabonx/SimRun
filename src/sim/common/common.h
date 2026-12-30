// common.h — what the sim libraries share: which process this is, SkyRoom's services, spawning helper processes,
// and an app's LaunchServices record.
// Compiled into each library that uses it, hidden: every image has its own copy.
#pragma once
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <xpc/xpc.h>

#define SR_HIDDEN __attribute__((visibility("hidden")))

// ---------- the process
// What this process is to SkyRoom, from SKYROOM_ROLE (set by SRSpawnHelper):
typedef enum {
  SRRoleApp,          // the app SkyRoom runs (or anything the app spawns by itself)
  SRRoleXPCService,   // a bundled XPC service spawned for the app (MTLCompilerService, SnapshotService)
  SRRoleExtension,    // a WebKit extension spawned for the app (WebContent, Networking, GPU)
  SRRoleDaemon,       // a daemon of the runtime that shows its things in the app's SpringBoard (app/springboard/)
  SRRoleSpringBoard,  // the runtime's SpringBoard, started by the app (app/springboard/)
  SRRoleSystemApp,    // an app of the runtime that SpringBoard starts (runningboardd/)
  SRRoleAppExtension, // an extension of the app that a daemon of the runtime starts (runningboardd/)
} SRRole;
SR_HIDDEN SRRole SRProcessRole(void);
SR_HIDDEN const char *SRRoleName(SRRole role);   // for SKYROOM_ROLE

// ---------- SkyRoom
// SkyRoom's port for this app's session (mach_ports_lookup()[SR_PORT_SLOT_HOST], protocol.h), MACH_PORT_NULL if none.
SR_HIDDEN mach_port_t SRSessionPort(void);
// A connection to one of SkyRoom's sim2host services (com.tabonx.skyroom*, published in simns), activated, its events going to
// `events` (nil: ignored) on `queue`. NULL when this SkyRoom doesn't serve it (one older than the library).
SR_HIDDEN xpc_connection_t SRHostConnect(const char *service, dispatch_queue_t queue, xpc_handler_t events);

// ---------- helper processes
// Spawn a helper the way launchd_sim or RunningBoard would start it for the app, and wait for its XPC listener.
// The child gets the app's environment and stdio (no other descriptors), SKYROOM_ROLE/SKYROOM_PARENT, and `insert` as
// DYLD_INSERT_LIBRARIES (file names in this library's directory, ':'-separated). It calls SRHelperCheckIn with its
// listener, whose port comes back in *listener. inNamespace: its bootstrap port is the app's namespace (the listener
// comes back through a name registered there); else it gets none and sim libxpc runs in null-bootstrap mode.
// Returns the child's pid, or -1 (it didn't start, or died or timed out before checking in).
typedef struct {
  const char *path;
  SRRole role;
  const char *insert;
  NSArray<NSString *> *environment;   // NAME=value pairs to set, replacing the app's
  BOOL inNamespace;
  int timeoutSeconds;
  BOOL fromTemplate;                  // forked by SkyRoom, if it can, so it isn't our child (docs/launch.md)
  const char *tag;                     // for log lines: "[tag] ..."
} SRHelper;
SR_HIDDEN pid_t SRSpawnHelper(const SRHelper *helper, mach_port_t *listener);
SR_HIDDEN pid_t SRHelpedApp(void);   // in the helper: the app
// In the helper: send `listener`'s port to the app that spawned us, and exit when it does. Exits at once if it is gone.
SR_HIDDEN kern_return_t SRHelperCheckIn(xpc_connection_t listener);

// ---------- LaunchServices
// A subclass of one of its record classes, not registered yet, whose getters answer nil or 0 (record.m).
SR_HIDDEN Class SRStubRecordClass(Class base, const char *name);
// A stand-in for the LSApplicationRecord of an app (record.m); nil on an iOS without such records. `container`, its data
// container, and `vendor`, its identifierForVendor, may be nil.
SR_HIDDEN id SRApplicationRecord(NSBundle *bundle, NSURL *container, NSUUID *vendor);
// Does `skyroom store` for the app that this process is, or stands in for if it isn't `running` (store.m): what it answers,
// or nil and why. Waits for storekitd.
SR_HIDDEN NSDictionary *SRStore(NSDictionary *args, BOOL running, NSString **problem);
// Has the app sell what the file of its Xcode scheme says, unless `skyroom store` chose another or none. Returns why it can't, or
// nil. Before the app first asks StoreKit.
SR_HIDDEN NSString *SRStoreUseScheme(void);
// Has UTType answer from the declarations of the runtime and the app (types.m).
SR_HIDDEN void SRTypesStart(void);
