// client.h — what simrun's commands share: reaching SimRun over its socket, options, printing.
#pragma once
#import <Foundation/Foundation.h>
#include "simrund_proto.h"

int Fail(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
int Usage(void);   // simrun.m
void Print(NSString *s);
void PrintTable(NSArray<NSArray<NSString *> *> *rows);

NSString *OwnApp(void);
int Connect(BOOL start);
NSDictionary *Request(NSDictionary *req, BOOL start);

NSString *ParseOptions(NSArray<NSString *> *args, NSDictionary<NSString *, NSString *> *names, NSSet<NSString *> *flags,
                       NSSet<NSString *> *lists, BOOL stopAtPositional, NSMutableDictionary *options, NSMutableArray *positional);
NSString *AbsolutePath(NSString *p);

int Skill(NSArray<NSString *> *args);   // skill.m
