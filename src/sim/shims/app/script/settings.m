// settings.m — app.set() and app.settings(): the settings module for scripts and `skyroom set`.
#include "bindings.h"
#include "scenes/scenes.h"
#include "settings/settings.h"

void SRInstallSettingsBindings(JSValue *native) {
  native[@"settings"] = @{
    @"get": ^JSValue *{
      return SRToJS(SRSettings());
    },
    @"stays": ^{
      return SRScenesStays();
    },
    @"set": ^id(JSValue *changes) {
      return SRTakeSettings(changes, SRSettingsChange);
    },
  };
}
