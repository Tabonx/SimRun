// statusbar.h — the status bar above the app, drawn by SpringBoard's own view (docs/scenes.md).
#pragma once
#import "common.h"

// Fixes a part of the status bar as `simctl status_bar override` does, or shows the real value again (nil). Main thread.
// Keys: status-bar (on, off), time, data-network, wifi-mode, wifi-bars, cellular-mode, cellular-bars, operator-name,
// battery-state, battery-level. The value must be one SRStatusBarValues allows.
SR_HIDDEN void SRStatusBarSet(NSString *key, NSString *value);
// The status bar's keys, each with its allowed values; an empty array: any text, a one-element array: "0-<n>".
SR_HIDDEN NSDictionary<NSString *, NSArray<NSString *> *> *SRStatusBarValues(void);
