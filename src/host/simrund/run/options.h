// options.h — how a person runs an app: what the Run sheet (sheet.h) sets, kept for each app and profile.
#pragma once
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface SRRunOptions : NSObject
@property(copy, nullable) NSString *runtime, *device;      // a build and an identifier; nil: what SimRun would choose
@property (copy) NSString *arguments, *environment;        // as typed: words as in a shell, and a NAME=value on each line
@property (readonly) NSMutableDictionary<NSString *, NSString *> *variables;   // those of docs/reference.md that the sheet has controls for
// Those of an app's profile (nil: the default one). One that has none starts with those of the default one.
+ (instancetype)optionsFor:(NSString *)identifier profile:(nullable NSString *)profile;
- (void)keepFor:(NSString *)identifier profile:(nullable NSString *)profile;
+ (void)forget:(NSString *)identifier profile:(nullable NSString *)profile;
@property (readonly) NSArray<NSString *> *words;
@property (readonly) NSDictionary<NSString *, NSString *> *lines;   // of `environment`
@property(readonly, nullable) NSString *problem;                    // a line of it that is none, or nil
@end
NS_ASSUME_NONNULL_END
