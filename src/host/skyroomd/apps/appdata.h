// appdata.h — an app's data as it is on disk: its profiles (containers.h), its saved states (server/state.m) and what it shares
// with other apps.
#pragma once
#import <Foundation/Foundation.h>
#import "device/environment.h"

NS_ASSUME_NONNULL_BEGIN
#define SRStatePart @"iOS"   // the folder of a saved state with its app groups and keychain items

// <data>/States/<bundle ID>, with a directory for each state
NSString *SRStatesOf(NSString *identifier);
// { id, name, savedAt: date, profile: the one it is from }, or nil
NSDictionary *_Nullable SRStateNamed(NSString *name, NSString *identifier);
NSArray<NSDictionary *> *SRSavedStates(NSString *identifier);   // by name

// Where the app was when it last ran, which may be where macOS would ask the user (closed.h). nil: it never did
NSString *_Nullable SRPathOfApp(NSString *identifier);
// Why nobody can say what is the app's among what apps share, or nil: its extensions are in a folder that macOS guards.
NSString *_Nullable SRProblemWithMakers(NSString *identifier, NSString *_Nullable profile);

// Whose app groups and keychain items are the app's: its own and its extensions'. nil, everyone's: in a named profile there are no others.
NSSet<NSString *> *_Nullable SRMakersFor(NSString *identifier, NSString *_Nullable profile);
#define SRAppGroupsFolder @"Containers/Shared/AppGroup"
#define SRContainerMetadata @".com.apple.mobile_container_manager.metadata.plist"
// The app group containers of `makers` (nil: of all) in a directory of them: group identifier -> its directory's name.
NSDictionary<NSString *, NSString *> *SRAppGroupsIn(NSString *directory, NSSet<NSString *> *_Nullable makers);

// What an app in a profile loses when its data is replaced by that at `from`, a saved state's directory, nil: by none. Restoring a state
// (server/state.m) deletes these files, groups and keychain items and no others, and question.h asks for them.
@interface SRDataLoss : NSObject
@property(readonly, nullable) NSString *container;                     // nil: there is none
@property (readonly) NSDictionary<NSString *, NSString *> *groups;     // as SRAppGroupsIn()
@property(readonly, nullable) NSArray<NSDictionary *> *keychainItems;  // as in keychain.h, nil: there is no file, or it is damaged
@property(readonly, nullable) NSString *problem;                       // why it can't be replaced, nil: it can
@property (readonly) BOOL isNothing;
- (instancetype)initWithIdentifier:(NSString *)identifier profile:(nullable NSString *)profile from:(nullable NSString *)from;
@end

// On a profile's container that only headless runs have used, so nobody misses it: it may go once it is unused.
BOOL SRIsDisposable(NSString *container);
void SRSetDisposable(NSString *container, BOOL disposable);
// The keychain items of the app in the profile, each with the `file` it is in. nil: a file is damaged.
NSArray<NSDictionary *> *_Nullable SRKeychainItemsOf(NSString *identifier, NSString *_Nullable profile);
uint64_t SRSizeOf(NSString *directory);   // takes a moment for a large one
NS_ASSUME_NONNULL_END
