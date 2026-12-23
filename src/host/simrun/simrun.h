// simrun.h — what the simrun command's files share (simrun.m).
#pragma once
#import <Foundation/Foundation.h>

int Fail(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);   // prints it and returns 1
int Usage(void);
int Connect(BOOL start);
NSString *OwnApp(void);
NSString *AbsolutePath(NSString *path);
NSString *ParseOptions(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                       NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional);

int Test(NSArray<NSString *> *args);   // test.m
