// tcc — app.dylib module: privacy permissions for the resources SkyRoom fakes (SIM platform; see tcc.h).
// Frameworks ask the device's tccd whether the app may use a protected resource. For the services other modules register
// we answer instead, as iOS would: not determined until the app asks, then allowed (as if the user tapped Allow; or by
// their answer, ask.m) and remembered in its data container. The app's permission rests on SkyRoom's own on the Mac
// (include/privacy.h): without that one the app is denied.
// Frameworks ask through TCC.framework, whose messages to tccd are answered in this process (shims/tccd/server.h).
// Env: TCC_VERBOSE=1.
#import <Foundation/Foundation.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <xpc/xpc.h>
#include "privacy.h"
#import "app.h"
#include "springboard/springboard.h"
#import "system/system.h"
#include "tcc.h"

@interface NSObject (SRContacts)
+ (instancetype)sharedInstance;
- (void)resetCachedStatus;
@end

static int gVerbose;
#define LOG(...) \
  do { \
    if (gVerbose) { \
      fprintf(stderr, "[tcc] " __VA_ARGS__); \
    } \
  } while (0)

// ---------- the services we answer
#define MAX_SERVICES 64
static const SRTCCService *gServices[MAX_SERVICES];
static os_unfair_lock gServicesLock = OS_UNFAIR_LOCK_INIT;

void SRTCCRegister(const SRTCCService *s) {
  os_unfair_lock_lock(&gServicesLock);
  int i = 0;
  while (i < MAX_SERVICES && gServices[i] && strcmp(gServices[i]->service, s->service)) {
    i++;
  }
  if (i < MAX_SERVICES) {
    gServices[i] = s;
  }
  os_unfair_lock_unlock(&gServicesLock);
  if (i == MAX_SERVICES) {
    fprintf(stderr, "[tcc] too many services: %s left to tccd\n", s->service);
  }
}
static const SRTCCService *service_named(const char *name) {
  const SRTCCService *found = NULL;
  os_unfair_lock_lock(&gServicesLock);
  for (int i = 0; i < MAX_SERVICES && gServices[i] && !found; i++) {
    if (!strcmp(gServices[i]->service, name)) {
      found = gServices[i];
    }
  }
  os_unfair_lock_unlock(&gServicesLock);
  return found;
}

// ---------- SkyRoom's side (SRPV_SERVICE in skyroomd): its permission on the Mac, and asking macOS for it
static xpc_connection_t privacy_host(void) {
  static xpc_connection_t c;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    c = SRHostConnect(SRPV_SERVICE, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), nil);
    if (!c) {
      fprintf(stderr, "[tcc] no %s: SkyRoom's permissions can't be checked, the app is denied\n", SRPV_SERVICE);
    }
  });
  return c;
}
// SkyRoom's permission, from its reply (one of privacy.h's strings, which outlive the reply); denied if there is none.
static const char *host_status(xpc_object_t reply) {
  const char *st = reply && xpc_get_type(reply) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_string(reply, "status") : NULL;
  if (!st) {
    return SRPV_DENIED;
  }
  return !strcmp(st, SRPV_AUTHORIZED) ? SRPV_AUTHORIZED : !strcmp(st, SRPV_UNDETERMINED) ? SRPV_UNDETERMINED
       : !strcmp(st, SRPV_RESTRICTED) ? SRPV_RESTRICTED : SRPV_DENIED;
}
static xpc_object_t host_message(const char *op, const char *permission) {
  xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_string(m, "op", op);
  xpc_dictionary_set_string(m, "service", permission);
  return m;
}

// ---------- the app's own answers
// Remembered as iOS remembers them: in its data container, so they go with the container (a reset container is a
// reinstalled app). { service: "allowed", "limited", "write-only" or "denied" }
static NSDictionary<NSString *, NSNumber *> *answers(void) {
  return @{ @"allowed": @(SRTCCAllowed), @"limited": @(SRTCCLimited), @"write-only": @(SRTCCWriteOnly), @"denied": @(SRTCCDenied) };
}
static NSString *decisions_path(void) {
  const char *home = getenv("HOME");
  return home ? [@(home) stringByAppendingPathComponent:@"Library/SkyRoom/Permissions.plist"] : nil;
}
static NSDictionary *decisions(void) {
  NSString *p = decisions_path();
  NSDictionary *d = p ? [NSDictionary dictionaryWithContentsOfFile:p] : nil;
  return [d isKindOfClass:NSDictionary.class] ? d : @{};
}
BOOL SRTCCEntitled(const SRTCCService *s) {
  for (NSString *key in @[ @"allow", @"allow.overridable", @"allow-or-regional-prompt", @"allow-or-regional-prompt.overridable" ]) {
    NSArray *services = SRAppEntitlements()[[@"com.apple.private.tcc." stringByAppendingString:key]];
    if ([services isKindOfClass:NSArray.class] && [services containsObject:@(s->service)]) {
      return YES;
    }
  }
  return NO;
}
static SRTCCRight app_right(const SRTCCService *s) {
  NSString *decision = decisions()[@(s->service)];
  NSNumber *right = decision ? answers()[decision] : nil;
  return right ? (SRTCCRight)right.intValue : SRTCCEntitled(s) ? SRTCCAllowed : SRTCCUndetermined;
}
static BOOL may_ask(const SRTCCService *s) {
  SRTCCRight own = app_right(s);
  return own == SRTCCUndetermined || (own == SRTCCWriteOnly && s->wanted == SRTCCAllowed);
}
static void remember(const SRTCCService *s, SRTCCRight right) {
  NSString *p = decisions_path();
  NSMutableDictionary *d = [decisions() mutableCopy];
  NSString *decision = [answers() allKeysForObject:@(right)].firstObject;
  if (!p || d[@(s->service)] == decision || [d[@(s->service)] isEqual:decision]) {
    return;
  }
  d[@(s->service)] = decision;
  [NSFileManager.defaultManager createDirectoryAtPath:p.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
  [d writeToFile:p atomically:YES];
  SRConditionsTellPrivacy();
}

// On a device, an app that asks without saying why (its usage description) is ended by iOS. Only apps: a bare binary
// has no Info.plist, and WebKit's extensions ask for their app.
static BOOL usage_missing(const SRTCCService *s) {
  NSBundle *b = NSBundle.mainBundle;
  if (!s->usageKey || ![b.bundlePath.pathExtension isEqualToString:@"app"] || [b objectForInfoDictionaryKey:@(s->usageKey)]) {
    return NO;
  }
  static NSMutableSet<NSString *> *warned;
  static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
  os_unfair_lock_lock(&lock);
  BOOL first = ![warned containsObject:@(s->service)];
  [warned ?: (warned = [NSMutableSet set]) addObject:@(s->service)];
  os_unfair_lock_unlock(&lock);
  if (first) {
    fprintf(stderr, "[tcc] %s asked for %s without %s in its Info.plist: SkyRoom denies it, iOS may also end the app\n",
                     getprogname(), s->service, s->usageKey);
  }
  return YES;
}

// Contacts asks once, since iOS ends an app whose permission changes.
static void forget_answers(void) {
  [[NSClassFromString(@"CNAuthorizationContext") sharedInstance] resetCachedStatus];
}

static void settled(const SRTCCService *s, SRTCCRight right) {
  if (s->changed) {
    s->changed(right);
  }
}

static SRTCCRight current_right(const SRTCCService *s) {
  const char *permission = s->macPermission ? s->macPermission() : NULL;
  const char *mac = SRPV_AUTHORIZED;
  if (permission) {
    xpc_connection_t c = privacy_host();
    mac = c ? host_status(xpc_connection_send_message_with_reply_sync(c, host_message("status", permission))) : SRPV_DENIED;
  }
  SRTCCRight own = app_right(s);
  SRTCCRight right = !strcmp(mac, SRPV_AUTHORIZED) || own == SRTCCDenied ? own
                   : !strcmp(mac, SRPV_UNDETERMINED) ? SRTCCUndetermined : SRTCCDenied;
  settled(s, right);
  return right;
}
SRTCCRight SRTCCCurrentRight(const char *service) {
  const SRTCCService *s = service_named(service);
  return s ? current_right(s) : SRTCCDenied;
}

void SRTCCDecide(const char *service, SRTCCRight right) {
  const SRTCCService *s = service_named(service), unregistered = { .service = service };   // as the app starts
  remember(s ?: &unregistered, right);
  if (s) {
    forget_answers();
    current_right(s);   // tells the module
  }
}

void SRTCCForgetAll(void) {
  NSString *p = decisions_path();
  if (p) {
    [NSFileManager.defaultManager removeItemAtPath:p error:NULL];
  }
  forget_answers();
}

// The app gets `right`, if SkyRoom has or gets its own permission on the Mac.
static void give_right(const SRTCCService *s, SRTCCRight right, BOOL sync, void (^done)(SRTCCRight given)) {
  void (^finish)(const char *) = ^(const char *mac) {
    SRTCCRight given = !strcmp(mac, SRPV_AUTHORIZED) && app_right(s) != SRTCCDenied ? right : SRTCCDenied;
    if (given != SRTCCDenied) {
      remember(s, given);
    }
    LOG("%s: SkyRoom's permission %s; the app is %s\n", s->service, mac, given == SRTCCDenied ? "denied" : "allowed");
    settled(s, given);
    if (s->macPermission) {   // macOS may have answered, though the app's own right is what it was
      SRConditionsTellPrivacy();
    }
    done(given);
  };
  const char *permission = s->macPermission ? s->macPermission() : NULL;
  xpc_connection_t c = permission ? privacy_host() : NULL;
  if (!permission || right == SRTCCDenied) {
    finish(SRPV_AUTHORIZED);   // nothing of the Mac's, or nothing to ask it for
  } else if (!c) {
    finish(SRPV_DENIED);
  } else if (sync) {
    finish(host_status(xpc_connection_send_message_with_reply_sync(c, host_message("request", permission))));
  } else {
    xpc_connection_send_message_with_reply(c, host_message("request", permission), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0),
                                              ^(xpc_object_t r) {
      finish(host_status(r));
    });
  }
}

static void request_right(const SRTCCService *s, BOOL sync, xpc_object_t message, SRTCCDone done) {
  SRTCCRight right = !may_ask(s) ? app_right(s) : usage_missing(s) ? SRTCCDenied : s->wanted ?: SRTCCAllowed;
  if (!SRSpringBoardOn() || !may_ask(s) || right == SRTCCDenied) {
    give_right(s, right, sync, ^(SRTCCRight given) {
      done(given, NULL);
    });
    return;
  }
  dispatch_semaphore_t answered = sync ? dispatch_semaphore_create(0) : NULL;
  SRTCCAskUser(s, message, ^(SRTCCRight answer, xpc_object_t reply) {
    if (answer >= SRTCCAllowed) {
      remember(s, answer);
      give_right(s, answer, YES, ^(SRTCCRight given) {
        done(given, given == answer ? reply : NULL);
      });
    } else {
      if (app_right(s) != SRTCCWriteOnly) {   // it keeps what it had before it asked for more
        remember(s, answer);
      }
      settled(s, answer);
      done(answer, reply);
    }
    if (sync) {
      dispatch_semaphore_signal(answered);
    }
  });
  if (sync) {
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
  }
}
void SRTCCRequest(const char *service, BOOL sync, void (^done)(SRTCCRight right)) {
  const SRTCCService *s = service_named(service);
  if (s) {
    request_right(s, sync, NULL, ^(SRTCCRight right, xpc_object_t reply) {
      done(right);
    });
  } else {
    done(SRTCCDenied);
  }
}

// ---------- tccd
static atomic_bool gAllowAll;
void SRTCCAllowAll(BOOL allow) {
  gAllowAll = allow;
  forget_answers();
}

void SRTCCStart(void) {
  gVerbose = getenv("TCC_VERBOSE") != NULL;
  SRTCCServe(^(NSString *name, BOOL ask, xpc_object_t message, SRTCCDone done) {
    if (gAllowAll) {
      done(SRTCCAllowed, NULL);
      return;
    }
    const SRTCCService *s = service_named(name.UTF8String);
    if (!s && SRSpringBoardOn()) {
      SRTCCService *other = calloc(1, sizeof *other);
      other->service = strdup(name.UTF8String);
      SRTCCRegister(other);
      s = other;
    }
    SRTCCRight right = s ? current_right(s) : SRTCCDenied;
    LOG("%s: %s, %d\n", name.UTF8String, ask ? "asked" : "looked up", right);
    if (s && ask && right == SRTCCUndetermined) {
      request_right(s, NO, message, done);
    } else {
      done(right, NULL);
    }
  });
}
