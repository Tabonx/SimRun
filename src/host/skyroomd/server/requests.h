// requests.h — every request a client can send (requests.m).
#pragma once
#import "server.h"

@interface SRServer (Requests)
- (void)answer:(NSDictionary *)request client:(SRClient *)client;   // or says what is wrong with it
@end
