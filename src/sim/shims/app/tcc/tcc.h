// tcc.h — the tcc module's services: privacy permissions SimRun answers for the app instead of the device's tccd.
// A module that fakes a protected resource registers its TCC service here (the audio module: the microphone).
// The other services are denied.
#pragma once
#import "common.h"
#include "server.h"   // SRTCCRight, the app's right to a service

typedef struct {
  const char *service;              // tccd's name for it: kTCCServiceMicrophone...
  const char *usageKey;             // the Info.plist key an app must have to ask: NSMicrophoneUsageDescription..., or NULL
  // SimRun's own permission on the Mac that the app's rests on (privacy.h: SRPV_MICROPHONE...), NULL for none
  const char *(*macPermission)(void);
  void (*changed)(SRTCCRight right);   // the app's right, each time it is looked up or decided (any thread); or NULL
} SRTCCService;

// Answer `service` for the app from now on. `service` must outlive the process.
SR_HIDDEN void SRTCCRegister(const SRTCCService *service);
// The app's right to a registered service now, without asking anyone.
SR_HIDDEN SRTCCRight SRTCCCurrentRight(const char *service);
// The app asks for it: SimRun asks macOS for its own permission if that is undetermined (macOS's prompt), and with it
// the app is allowed, as if the user tapped Allow. `done` is called once: on a global queue, or before this returns
// when `sync`.
SR_HIDDEN void SRTCCRequest(const char *service, BOOL sync, void (^done)(SRTCCRight right));
// While SimRun itself uses the app's process: every question is answered with allowed, and none is remembered.
SR_HIDDEN void SRTCCAllowAll(BOOL allow);
// The app's own answer, as if the user changed it in Settings (`simrun privacy`): undetermined forgets it.
SR_HIDDEN void SRTCCDecide(const char *service, SRTCCRight right);
