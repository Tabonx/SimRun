// foragent.h — Copy for Agent after a crash: what an agent needs to act on it without a question, and nothing that could be a
// secret. Values that a person or a program chose, those of variables and arguments, are left out.
#pragma once
#import <Foundation/Foundation.h>

// `run`: its record (simrund_runs_dir), with the crash; `request`: the one it came from; `socket`: of its SimRun, nil: the usual one.
NSString *SRCrashForAgent(NSDictionary *run, NSDictionary *request, NSString *socket);
