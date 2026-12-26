// crashes.h — the runs of the person that crashed and that they haven't looked at (server/record.m has them on disk).
#pragma once
#import <Foundation/Foundation.h>

@interface SRCrashes : NSObject
- (instancetype)initWithRuns:(NSString *)folder;
@property (copy) dispatch_block_t onChange;
@property (copy) void (^onCrash)(NSDictionary *run);   // a new one, once it is known why
@property (readonly) NSArray<NSDictionary *> *unseen;  // the newest first, as on disk
- (void)read;
- (void)saw:(NSString *)launchID;
@end
// "Index out of range, FeedStore.swift:88"
NSString *SRWhyItCrashed(NSDictionary *run);
