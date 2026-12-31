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
      NSDictionary *pairs = changes.isObject ? [changes toDictionary] : nil;
      if (!pairs.count) {
        return SRThrow(@"app.set takes the settings and their values, such as { appearance: \"dark\" }");
      }
      NSMutableDictionary *strings = [NSMutableDictionary dictionary];
      [pairs enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        strings[key] = [value description];
      }];
      NSString *problem = SRSettingsChange(strings);
      return problem ? SRThrow(problem) : nil;
    },
  };
}
