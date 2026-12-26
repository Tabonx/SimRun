// question.h — the one question before the data of an app in a profile is deleted or replaced.
#pragma once
#import <Cocoa/Cocoa.h>

typedef NS_ENUM(NSInteger, SRDataAnswer) { SRDataCancel, SRDataReplace, SRDataNewProfile };

@interface SRDataQuestion : NSObject
@property (copy) NSString *identifier, *name;   // the app's, the first as its data goes by (environment.h)
@property (copy) NSString *profile;             // nil: the default one
@property (copy) NSString *state;               // the saved state whose data it gets, nil: none
@property (copy) NSString *socket;              // of the SimRun whose runs in the profile end
@property BOOL offersNewProfile;
// As a sheet of `window`, nil: on its own. A profile without data is SRDataReplace at once. `done` runs on the main thread.
- (void)askOn:(NSWindow *)window then:(void (^)(SRDataAnswer answer))done;
@end
