// server.h — what the parts of the SimRun host process share (simrund.m has the whole picture): a launch request, a
// simns, and SRServer, one class implemented in several files.
//
//   simrund.m   main, the process's lifecycle, what the launcher asks for, the idle exit
//   menus.m     the menu bar
//   simns.m     a simns per runtime, and the Mac-side services published in each
//   launch.m    launching an app: its environment, its namespace, its session
//   clients.m   the socket: `simrun`'s requests (simrund_proto.h)
#pragma once
#import <Cocoa/Cocoa.h>
#include <spawn.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <libproc.h>
#include <sys/proc.h>
#include <servers/bootstrap.h>
#include "session/session.h"
#include "session/mirrorwindow.h"
#include "device/environment.h"
#include "device/pairing.h"
#include "apps/library.h"
#include "apps/devicebuild.h"
#include "launcher/launcher.h"
#include "sim2host/pasteboardhost.h"
#include "sim2host/docpickerhost.h"
#include "sim2host/privacyhost.h"
#include "sim2host/motionhost.h"
#include "sim2host/camerahost.h"
#include "keychain/keychainwindow.h"
#include "clitool.h"
#include "remote/remote.h"
#include "inspector/layerwindow.h"
#include "inspector/layermirror.h"
#include "inspector/layerscene.h"
#include "apps/launchoptions.h"
#include "simns_proto.h"
#include "simrund_proto.h"
#include "sim2host/gpuhost.h"
#include "pboard.h"
#include "docpicker.h"
#include "privacy.h"
#include "motion.h"
#include "camera.h"

typedef NS_ENUM(NSInteger, SRMode) { SRModeGUI, SRModeServe };

void SRLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
#define LOG SRLog

// A pending/active launch request.
@interface SRRequest : NSObject
@property NSArray<NSString *> *argv, *env;
@property NSString *cwd, *title, *appPath;
@property NSString *bundleID;                      // the app's (nil for a bare binary)
@property NSString *deviceBuild;                   // a device build's bundle (appPath): runs as its simulator copy
@property NSString *problem;                       // why it can't launch, found before launching
@property NSString *runtimeRoot;                   // the iOS runtime it runs on
@property SRDeviceType *device;                    // the device type it runs as
@property NSString *profile;                       // the app's profile (data container) it runs in; nil = its default one
@property BOOL headless;                           // no window (simrun run --headless)
@property BOOL withWatchApp;                       // also run the Watch app it contains on the paired watch (--with-watch-app)
@property NSArray<NSString *> *pickPresets;        // what its file pickers choose, with no panel (simrun run --pick)
@property int sock;
@property int fd0, fd1, fd2;   // client connection (-1 if none) and the app's stdio (-1 = inherit)
@property int captureFD;                           // read end of the app's output pipe (launcher launches), or -1
@property SRSession *session;
@property dispatch_source_t eofSource;
@end

static inline BOOL SameProfile(NSString *a, NSString *b) {
  return a == b || [a isEqualToString:b];
}

// One `simns --serve`: the launchd_sim stand-in for the apps on one runtime, and that runtime's shared daemons.
@interface SRSimns : NSObject
@property NSString *root;
@property mach_port_t ctlPort;   // our receive port: simns sends SIMNS_MSG_HELLO here
@property mach_port_t control;   // simns's control port (send right); set once it said hello
@property pid_t pid;
@property dispatch_source_t ctlSource;
@end

@interface SRServer : NSObject <NSApplicationDelegate, SRLauncherDelegate, NSMenuDelegate> {
 @package
  SRMode _mode;
  NSArray<NSString *> *_args;
  BOOL _interactive;             // the launcher has been used: stay until quit
  NSMutableDictionary<NSString *, SRSimns *> *_simns;   // by runtime root
  dispatch_source_t _listenSource, _sigSource;
  int _listenFd;
  NSString *_socketPath;
  NSMutableArray<SRRequest *> *_preparing, *_pending, *_active;   // device builds being converted, waiting for simns, running
  NSMutableArray<NSString *> *_openAtLaunch;
  NSTimer *_idleTimer;
  SRLauncher *_launcher;
  SRPairing *_pairing;   // SimRun's iPhone and Apple Watch
  NSMenuItem *_quitServerItem, *_quitAppItem;   // ⌘Q quits the app whose window is key, else SimRun
  SRPasteboardHost *_pasteboard;
  mach_port_t _pasteboardPort;
  SRDocumentPickerHost *_docPicker;
  mach_port_t _docPickerPort;
  SRPrivacyHost *_privacy;
  mach_port_t _privacyPort;
  SRMotionHost *_motion;
  mach_port_t _motionPort;
  SRCameraHost *_camera;
  mach_port_t _cameraPort;
  BOOL _gpuStarted;
  mach_port_t _iosurfacePort, _metalPort;
  mach_port_t _audioPort;
  dispatch_source_t _audioDeath;
  BOOL _launched;
  SRRemoteControl *_remote;
  NSMenuItem *_remoteItem;
}
- (instancetype)initWithMode:(SRMode)mode args:(NSArray<NSString *> *)args;
- (SRRequest *)requestForApp:(SRAppInfo *)app profile:(NSString *)profile;
- (void)scheduleIdleCheck;
@end

@interface SRServer (Menus)
- (void)buildMenus;
@end

@interface SRServer (Simns)
- (SRSimns *)simnsForRoot:(NSString *)root;
- (mach_port_t)newNamespaceIn:(SRSimns *)ns;
@end

@interface SRServer (Launch)
- (NSArray<NSString *> *)environmentFrom:(NSArray<NSString *> *)base for:(SRRequest *)r extraLibrary:(NSString *)extra
                               overrides:(NSDictionary<NSString *, NSString *> *)overrides;
- (void)prepare:(SRRequest *)r;
- (void)launch:(SRRequest *)r;
@end

@interface SRServer (Clients)
- (BOOL)startListening;
- (void)forwardToRunningInstance;
- (NSArray<SRRequest *> *)runningInstances;
- (void)reply:(SRRequest *)r dict:(NSDictionary *)d;
- (void)closeClient:(SRRequest *)r;
@end
