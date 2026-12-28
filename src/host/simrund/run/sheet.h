// sheet.h — the Run sheet: which build runs, where and how. It starts the run itself.
#pragma once
#import "run.h"

NS_ASSUME_NONNULL_BEGIN
@interface SRRunSheet : NSObject
// `builds`: what can be chosen instead of the run's. On `window`, or, nil, in a window of its own. `done`: it has closed.
+ (void)showFor:(SRRun *)run builds:(nullable NSArray<SRBuild *> *)builds on:(nullable NSWindow *)window then:(nullable dispatch_block_t)done;
@end
// Starts it, once the person has agreed to what data goes: that of a profile that has some and is to be given other.
// `window` nil: asks in a window of its own. `done`: whether it starts.
void SRStartOnceAgreed(SRRun *run, NSWindow *_Nullable window, void (^done)(BOOL starts));
NS_ASSUME_NONNULL_END
