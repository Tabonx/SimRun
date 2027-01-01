// tcc.h — the tcc module's services: privacy permissions SkyRoom answers for the app instead of the device's tccd.
// A module that fakes a protected resource registers its TCC service here (the audio module: the microphone).
// The other services are denied, but the user can allow them with springboard=on.
#pragma once
#import "common.h"
#include "server.h"   // SRTCCRight, the app's right to a service

typedef struct {
  const char *service;              // tccd's name for it: kTCCServiceMicrophone...
  const char *usageKey;             // the Info.plist key an app must have to ask: NSMicrophoneUsageDescription..., or NULL
  // SkyRoom's own permission on the Mac that the app's rests on (privacy.h: SRPV_MICROPHONE...), NULL for none
  const char *(*macPermission)(void);
  void (*changed)(SRTCCRight right);   // the app's right, each time it is looked up or decided (any thread); or NULL
  SRTCCRight wanted;                // what the app asks for, if the user can give less than everything
} SRTCCService;

// Answer `service` for the app from now on. `service` must outlive the process.
SR_HIDDEN void SRTCCRegister(const SRTCCService *service);
// An app of the system has what its entitlements say, without asking.
SR_HIDDEN BOOL SRTCCEntitled(const SRTCCService *service);
// The app's right to a registered service now, without asking anyone.
SR_HIDDEN SRTCCRight SRTCCCurrentRight(const char *service);
// The app asks for it. With springboard=on (settings.h) the user is asked, else it is as if they tapped Allow. Then
// SkyRoom asks macOS for its own permission if that is undetermined (macOS's prompt): the app needs it too. `done` is
// called once: on a global queue, or before this returns when `sync`.
SR_HIDDEN void SRTCCRequest(const char *service, BOOL sync, void (^done)(SRTCCRight right));
// While SkyRoom itself uses the app's process: every question is answered with allowed, and none is remembered.
SR_HIDDEN void SRTCCAllowAll(BOOL allow);
// The app's own answer, as if the user changed it in Settings (`skyroom privacy`): undetermined forgets it.
SR_HIDDEN void SRTCCDecide(const char *service, SRTCCRight right);
SR_HIDDEN void SRTCCForgetAll(void);   // also what the app has asked for without a module registering it
// ask.m: the user is asked by the alert of iOS, or by more than one: until the last, the right is undetermined.
// `message` is the app's question to tccd, NULL if it asked another way.
SR_HIDDEN void SRTCCAskUser(const SRTCCService *service, xpc_object_t message, SRTCCDone done);
