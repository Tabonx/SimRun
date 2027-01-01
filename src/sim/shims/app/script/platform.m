// script — app.dylib module: the iOS side of the script engine (script/platform.h), with which `skyroom eval` runs
// JavaScript in the app (scripting.md), and the layer tree that is streamed to SkyRoom while it is being watched (inspect.md).
//
//   platform.m    starting the engine, and the messages on its port that aren't about scripts
//   ui.m          touches, keys and text through the hid module; the frame count (has the UI settled?); the view dump
//   ax.m          the accessibility elements a script sees: roles, states, visibility, refs, scrolling into view
//   inspect.m     the layer tree, whole and then what changed after each commit, for SkyRoom's inspector
//
// Env: SCRIPT_DISABLE (no scripts: SkyRoom is never told the script port), SCRIPT_PRELOAD (load accessibility at launch).
#include <mach/notify.h>
#include "bindings.h"
#include "protocol.h"
#include "render/pace.h"
#include "scenes/scenes.h"
#include "script/platform.h"
#import "system/system.h"

void SRInstallPlatformBindings(JSValue *native) {
  SRInstallUIBindings(native);
  SRInstallAXBindings(native);
  SRInstallSettingsBindings(native);
  SRInstallNetworkBindings(native);
  SRInstallSystemBindings(native);
  SRInstallWebBindings(native);
}

void SRRunOnMain(double ms, dispatch_block_t block) {
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(ms, 0) * NSEC_PER_MSEC)), dispatch_get_main_queue(), block);
}

BOOL SRHandleMessage(mach_msg_header_t *h) {
  if (h->msgh_id == SR_MSG_INSPECT_START && MACH_PORT_VALID(h->msgh_remote_port)) {   // inspect.m
    mach_port_t host = h->msgh_remote_port, notify = h->msgh_local_port;
    dispatch_async(dispatch_get_main_queue(), ^{
      SRInspectStart(host, notify);
    });
    return YES;
  }
  if (h->msgh_id == SR_MSG_INSPECT_EDIT) {   // inspect.m: change a layer
    NSData *d = SRMessageData(h);
    NSDictionary *edit = d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL] : nil;
    if ([edit isKindOfClass:NSDictionary.class]) {
      dispatch_async(dispatch_get_main_queue(), ^{
        NSString *problem = SRInspectEdit(edit);
        if (problem) {
          LOG("inspect: %s", problem.UTF8String);
        }
      });
    }
    return d != nil;
  }
  if (h->msgh_id == SR_MSG_APP_TERMINATE) {   // system/
    // not the main queue: a nested run loop in one of its blocks doesn't serve it, and the app does answer
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{
      SRLifecycleEnding();
    });
    CFRunLoopWakeUp(CFRunLoopGetMain());
    SRScenesTerminate();
    return YES;
  }
  if (h->msgh_id == SR_MSG_WATCHED) {
    SRRenderWatched();
    return YES;
  }
  if (h->msgh_id == SR_MSG_CONDITIONS) {   // system/
    SRConditionsTellPrivacy();
    return YES;
  }
  if (h->msgh_id == MACH_NOTIFY_DEAD_NAME) {   // the port of an inspect watcher that has gone
    mach_port_t name = ((mach_dead_name_notification_t *)h)->not_port;
    dispatch_async(dispatch_get_main_queue(), ^{
      SRInspectDeadName(name);
    });
    return YES;
  }
  return NO;
}

// Only the app does: the helper processes it spawns would say hello in its place.
void SRScriptStart(void) {
  if (!SRScriptServe(SRSessionPort())) {
    return;
  }
  SRSystemOn(@"layer", ^(NSDictionary *args, SRSystemReply reply) {   // skyroom inspect --set
    reply(nil, SRInspectEdit(args));
  });
  if (getenv("SCRIPT_PRELOAD")) {
    SRPreloadAccessibility();
  }
}
