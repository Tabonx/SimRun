// settings.m — app.set() and app.settings(): the settings module for scripts and `simrun set`.
#include "script.h"
#include "settings/settings.h"

void SRInstallSettingsBindings(JSValue *native) {
  native[@"settings"] = @{
    @"get": ^NSDictionary *{
      return SRSettings();
    },
    @"set": ^id(JSValue *changes) {
      NSMutableDictionary *strings = [NSMutableDictionary dictionary];
      [[changes toDictionary] enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        strings[key] = [value description];
      }];
      NSString *problem = SRSettingsChange(strings);
      return problem ? SRThrow(problem) : nil;
    },
  };
}
