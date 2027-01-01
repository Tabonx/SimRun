// server.h — tccd, for the process it is linked into: what a framework asks it is answered here.
#pragma once
#import <Foundation/Foundation.h>
#include <xpc/xpc.h>

typedef enum { SRTCCDenied = 0, SRTCCUndetermined = 1, SRTCCAllowed = 2, SRTCCLimited = 3, SRTCCWriteOnly = 4 } SRTCCRight;   // as tccd's auth_value has them

// Answers whether an app may use `service` (kTCCServicePhotos...), by calling `done` once, on any thread. `ask`: the
// user would be asked if they haven't been yet. `message` is the question as tccd gets it, and `reply`, or NULL, what a
// tccd replied. Without an answer, tccd isn't there.
typedef void (^SRTCCDone)(SRTCCRight right, xpc_object_t reply);
typedef void (^SRTCCAnswer)(NSString *service, BOOL ask, xpc_object_t message, SRTCCDone done);
__attribute__((visibility("hidden"))) void SRTCCServe(SRTCCAnswer answer);
// The process that `message` asks about, or 0 for the one that asks.
__attribute__((visibility("hidden"))) pid_t SRTCCSubject(xpc_object_t message);
