// simrun — what its commands in files of their own share with simrun.m.
#pragma once
#import <Foundation/Foundation.h>

int Fail(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);   // prints it; 1
int Usage(void);
void Print(NSString *s);
int Connect(BOOL start);
NSString *ParseOptions(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                       NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional);
NSString *AbsolutePath(NSString *p);

int Reload(NSArray<NSString *> *args);   // reload/
