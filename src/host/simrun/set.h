// set.h — `simrun set` and `simrun run --set`.
#pragma once
#import <Foundation/Foundation.h>

// The arguments of `simrun eval` that do what `simrun set <arguments>` asks for; nil and *problem if it can't be.
NSArray<NSString *> *SetArguments(NSArray<NSString *> *arguments, NSString **problem);
// The SIMRUN_SETTINGS variable (settings/settings.m) for `run --set` pairs; nil and *problem if one isn't key=value.
NSString *SetVariable(NSArray<NSString *> *pairs, NSString **problem);
