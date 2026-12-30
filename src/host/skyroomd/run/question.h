// question.h — the one question before the data of an app in a profile is deleted or replaced.
#pragma once
#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN
typedef NS_ENUM(NSInteger, SRDataAnswer) { SRDataCancel, SRDataReplace, SRDataNewProfile };

@interface SRDataQuestion : NSObject
@property (copy) NSString *identifier, *name;   // the app's, the first as its data goes by (containers.h)
@property(copy, nullable) NSString *profile;    // nil: the default one
@property(copy, nullable) NSString *state;      // the saved state whose data it gets, nil: none
@property(copy, nullable) NSString *socket;     // of the SkyRoom whose runs in the profile end, nil: none runs
@property BOOL offersNewProfile;
@property(copy, nullable) BOOL (^stands)(void); // NO: who asked can't have it any more, so there is no question, or no answer but Cancel
@property (readonly) NSArray<NSString *> *ends; // the launch IDs of the runs it has named, for `run` (server/requests.m): of no others
// As a sheet of `window`, nil: on its own; a window that has a sheet already is SRDataCancel. A profile without data is SRDataReplace
// at once. If what goes or ends can't be read, it says so instead, and that is SRDataCancel. A state that is saved anew meanwhile is asked for again. `done` runs on the main thread.
- (void)askOn:(nullable NSWindow *)window then:(void (^)(SRDataAnswer answer))done;
@end

NSString *SRFreeProfile(NSString *identifier);   // a name for a new one
NSString *SRShownProfile(NSString *_Nullable profile);
NS_ASSUME_NONNULL_END
