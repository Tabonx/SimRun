// chooser.h — Run App… (⌘N): type a few letters of an app's name, and Return runs its newest build.
#pragma once
#import "apps/builds.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRRunChooser : NSObject
// `choose`: the build, and whether its Run sheet is to open first.
- (instancetype)initWithApps:(SRApps *)apps choose:(void (^)(SRBuild *build, BOOL with))choose;
- (void)showOn:(NSWindow *)window;
- (void)refresh;                                           // the apps have changed
@end
NS_ASSUME_NONNULL_END
