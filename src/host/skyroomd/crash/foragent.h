// foragent.h — Copy for Agent, of a run or its crash: what an agent needs to act on it without a question, and nothing that could be
// a secret. The values of variables and arguments are left out; those of its conditions are there, as the commands that set them.
#pragma once
#import <Foundation/Foundation.h>

// `run`: its record (skyroomd_runs_dir), with the crash; `request`: the one it came from; `conditions`: as server/requests.m has them;
// `skyroom`: the command that reaches its SkyRoom (SRSkyroomCommand).
NSString *SRRunForAgent(NSDictionary *run, NSDictionary *request, NSDictionary *conditions, NSString *skyroom);
