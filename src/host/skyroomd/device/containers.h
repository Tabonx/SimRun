#pragma once
#import "environment.h"

NS_ASSUME_NONNULL_BEGIN
#define SR_MAC_IDENTIFIER @"macos:"   // before the bundle identifier of a macOS app, which an iOS app may have too

@interface SREnvironment (Containers)
// Each app's own data container — its HOME, like an iOS sandbox container: <data>/Containers/Data/Application/<id>,
// <id> being the app's bundle identifier (the executable's name for a bare binary). An app can also run in other
// profiles, each its own container of that app (<data>/Containers/Data/Profiles/<id>/<profile>), so it can run several
// times at once with separate data; profile nil is the default container. normalizedProfile: nil for nil, "" and
// "default", else the name; problemWithProfileName: why it can't be a profile name (it names a directory), or nil.
// Those of macOS apps are laid out the same in <data>/Containers/Data/Mac.
+ (nullable NSString *)normalizedProfile:(nullable NSString *)name;
+ (nullable NSString *)problemWithProfileName:(nullable NSString *)name;
+ (nullable NSString *)profile:(nullable NSString *)name of:(NSString *)identifier; // normalized, and spelled as on disk if it is there
+ (BOOL)profile:(nullable NSString *)a isProfile:(nullable NSString *)b;            // as the disk has it: whatever the case of its letters
+ (NSString *)containerIdentifierForExecutable:(NSString *)executable;
+ (NSString *)containerPathForIdentifier:(NSString *)identifier profile:(nullable NSString *)profile;
// Where an app in a profile has its app groups and keychain, laid out as in dataDirectory: there for the
// default profile, in the container for another. src/sim/common/groups.c knows it too.
+ (NSString *)sharedDirectoryForIdentifier:(NSString *)identifier profile:(nullable NSString *)profile;
+ (NSString *)createContainerForIdentifier:(NSString *)identifier profile:(nullable NSString *)profile; // the path, with Documents/, Library/, tmp/… made
// The apps that have a data container (identifiers, sorted), and an app's profiles: "default" (if it has its default
// container) first, then the others by name.
+ (NSArray<NSString *> *)containerIdentifiers;
+ (NSArray<NSString *> *)profilesForIdentifier:(NSString *)identifier;
@end
NS_ASSUME_NONNULL_END
