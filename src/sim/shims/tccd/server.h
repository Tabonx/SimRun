// server.h — tccd, for the process it is linked into: what a framework asks it is answered here.
#pragma once
#import <Foundation/Foundation.h>

typedef enum { SRTCCDenied = 0, SRTCCUndetermined = 1, SRTCCAllowed = 2 } SRTCCRight;   // as tccd's auth_value has them

// Answers whether an app may use `service` (kTCCServicePhotos...), by calling `done` once, on any thread. `ask`: the
// user would be asked if they haven't been yet. Without one, tccd isn't there.
typedef void (^SRTCCAnswer)(NSString *service, BOOL ask, void (^done)(SRTCCRight right));
__attribute__((visibility("hidden"))) void SRTCCServe(SRTCCAnswer answer);
