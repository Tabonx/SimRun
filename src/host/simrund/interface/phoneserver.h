// phoneserver.h — while the phone may see the runs, a server is there to show them (docs/remote.md).
#pragma once
#import <Foundation/Foundation.h>

// Starts one now if there is none, and again whenever it has gone. Not after a `simrun stop`, until something else has started it;
// `login` starts it then too.
void SRKeepPhoneServer(BOOL login);
