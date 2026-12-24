// statusbar.h — the status bar above the app, drawn by SpringBoard's own view (docs/scenes.md).
#pragma once
#import "common.h"

// The settings (settings/settings.h) that fix a part of the bar as `simctl status_bar override` does, each with its
// allowed values: none means any text, a single "0-<n>" a number.
SR_HIDDEN NSDictionary<NSString *, NSArray<NSString *> *> *SRStatusBarValues(void);
// How high SpringBoard's bar is on this screen. UIKit's own answer in an app is that of an older bar.
SR_HIDDEN CGFloat SRStatusBarHeight(long orientation);
// Shows the settings' values. Main thread.
SR_HIDDEN void SRStatusBarUpdate(void);
// What is behind the bar has changed at once: SpringBoard's Home Screen came or went. Main thread.
SR_HIDDEN void SRStatusBarSettle(void);
// Whether the bar still has to find out how bright it is behind it. Main thread.
SR_HIDDEN BOOL SRStatusBarSettling(void);
// Today at a time given as H:MM, 24 hours, which the bar shows as the region writes it (as simctl status_bar does); nil if
// it is no time.
NSDate *SRStatusBarTime(NSString *text);
