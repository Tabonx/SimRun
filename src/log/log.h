// log.h — what an app writes with Logger and os_log, in its log, and what went wrong in it, for skyroom eval to tell.
#pragma once
#import <Foundation/Foundation.h>

void SRLogStart(void);   // before any code of the app runs

void SRLogError(NSString *from, NSString *what);   // into that log, as if the app had written it with Logger
void SRLogPages(id webView);   // pages.m: what goes wrong on its pages too. Once it is made, before it loads one.

// Something that went wrong in the app: an error or a fault that it logged, or a request that failed, and what lists all of these. Any thread.
void SRLogTrouble(NSString *what, NSString *listedBy);
// What went wrong since the last call, a line for each, the same only once: the first three, then how many more there were.
NSArray<NSString *> *SRLogTakeTroubles(void);
