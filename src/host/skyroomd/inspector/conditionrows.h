// conditionrows.h — what the Conditions tab says of a run and offers for it, as data: `skyroom set`, `privacy` and `location` in words.
#pragma once
#import <Foundation/Foundation.h>

// `conditions`: as `server/requests.m` has them, and next: the date of the next launch, NSNull for the Mac's; `languages`: the app's.
// A row: { section, name, value, changed: bool, choices: [choice], note?, reset?: change, relaunch?: bool, index?: the choice that is chosen }
// A choice: { title, on: bool, change | choices | neither: only says something }, {} between two groups.
// A change, for SRServer -apply:to:: { set: { key: value } }, { perform: operation, args }, { date: NSDate or NSNull }, { ask: for what }.
NSArray<NSDictionary *> *SRConditionRows(NSDictionary *conditions, NSArray<NSString *> *languages);
#define SRAppearanceRow @"Appearance"
#define SRTextSizeRow @"Text size"

// The change that a command makes to `settings`: dark, larger, smaller, left or right; nil if there is nothing further.
NSDictionary *SRConditionStep(NSString *step, NSDictionary<NSString *, NSString *> *settings);
// All of `settings` back at their defaults
NSDictionary *SRConditionsAtDefault(NSDictionary<NSString *, NSString *> *settings);
