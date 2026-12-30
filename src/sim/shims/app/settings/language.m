// language — see language.h.
#import "language.h"
#import "settings.h"
#import "timezone.h"
#import "app.h"
#include <crt_externs.h>
#include <mach-o/dyld.h>

#define LOG(fmt, ...) fprintf(stderr, "[settings] " fmt "\n", ##__VA_ARGS__)

BOOL SRLocaleExists(NSString *identifier) {
  return [NSLocale.availableLocaleIdentifiers containsObject:[NSLocale canonicalLocaleIdentifierFromString:identifier]];
}

void SRLanguageApply(void) {
  NSMutableDictionary *added = [NSMutableDictionary dictionary];
  NSString *locale = SRSetting(@"locale"), *direction = SRSetting(@"layout-direction");
  if (locale) {
    added[@"AppleLanguages"] = @[ [NSLocale canonicalLanguageIdentifierFromString:locale] ];
    added[@"AppleLocale"] = [NSLocale canonicalLocaleIdentifierFromString:locale];
  }
  if (direction) {
    added[@"AppleTextDirection"] = added[@"NSForceRightToLeftWritingDirection"] = @([direction isEqualToString:@"rtl"]);
  }
  if (!added.count) {
    return;
  }
  NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
  NSMutableDictionary *arguments = [[defaults volatileDomainForName:NSArgumentDomain] mutableCopy];
  [arguments addEntriesFromDictionary:added];
  [defaults setVolatileDomain:arguments forName:NSArgumentDomain];
}

void SRLanguageRestart(void) {
  NSMutableArray *lines = [NSMutableArray array];
  [SRSettings() enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
    [lines addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
  }];
  setenv("SKYROOM_SETTINGS", [lines componentsJoinedByString:@"\n"].UTF8String, 1);
  SRTimeZoneSet(nil);
  char path[4 * MAXPATHLEN];
  uint32_t size = sizeof path;
  _NSGetExecutablePath(path, &size);
  SRScriptWillRestart();
  execve(path, *_NSGetArgv(), *_NSGetEnviron());
  LOG("can't start %s again: %s", path, strerror(errno));
}
