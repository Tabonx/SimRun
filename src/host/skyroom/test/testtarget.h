// testtarget.h — what `skyroom test` was given to run (docs/xctest.md): the test targets of an app, a test bundle or an
// .xctestrun file.
#pragma once
#import <Foundation/Foundation.h>

@interface TestTarget : NSObject
@property(copy) NSString *name;      // MyAppTests
@property(copy) NSString *module;    // its Swift module
@property(copy) NSString *bundle;    // .xctest
@property(copy) NSString *host;      // the app or xctest tool that runs it
@property(copy) NSString *app;       // UI tests: the app they test
@property(copy) NSArray<NSString *> *arguments, *appArguments;
@property(copy) NSDictionary<NSString *, NSString *> *environment, *appEnvironment;
@property(copy) NSArray<NSString *> *only, *skip, *products;   // products: the other apps the build made
@property(readonly) BOOL isUITest, isMac;
@property(readonly) NSString *platform;   // in the developer directory

- (BOOL)namesType:(NSString *)name;         // whether its binary has a type by that name, or one that ends with it
- (BOOL)surelyLacksSuite:(NSString *)name;  // NO too if its binary can't tell

// The targets in the file at `path`, or nil and why not. `app`: the app UI tests are about, when given a runner app.
+ (NSArray<TestTarget *> *)targetsAtPath:(NSString *)path app:(NSString *)app error:(NSString **)error;
+ (NSString *)developerDirectory;   // of the Xcode that is selected
@end
