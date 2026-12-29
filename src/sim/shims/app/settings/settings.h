// settings.h — what the Simulator's Features menu and `simctl ui`/`simctl status_bar` switch, for this app alone.
#pragma once
#import <UIKit/UIKit.h>
#include "common.h"

// The value set for `key`, nil while it is the default.
SR_HIDDEN NSString *SRSetting(NSString *key);
SR_HIDDEN NSDictionary<NSString *, NSString *> *SRSettings(void);
// Applies `changes` ("default" as a value: back to the default) on the main thread, all or none: returns why it can't.
NSString *SRSettingsChange(NSDictionary<NSString *, NSString *> *changes);
SR_HIDDEN UIColor *SRSettingColor(NSString *value);   // of "#RRGGBB", or nil
