// crashes.h — the runs that crashed and that the person hasn't looked at (server/record.m has them on disk).
#pragma once
#import <Foundation/Foundation.h>

@interface SRCrashes : NSObject
- (instancetype)initWithRuns:(NSString *)folder;
@property (copy) dispatch_block_t onChange;
@property (copy) void (^onCrash)(NSDictionary *run);   // a new one, once it is known why
@property (readonly) NSArray<NSDictionary *> *unseen;  // nil until read. The newest first, as on disk; none whose app its person, or an agent, has run again
- (void)read;
- (void)saw:(NSString *)launchID;
@end
// "Index out of range, FeedStore.swift:88"
NSString *SRWhyItCrashed(NSDictionary *run);
