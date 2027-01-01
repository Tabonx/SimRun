// privacy — `skyroom privacy`: the app's permissions, as the user would change them in Settings. The tcc module keeps
// them, but for the location's, which are locationd's; services nobody here answers for can't be changed.
#import <Foundation/Foundation.h>
#include <notify.h>
#import "app.h"
#import "system/system.h"
#import "tcc/tcc.h"

static NSString *const kGrant = @"grant", *const kRevoke = @"revoke", *const kReset = @"reset";

static void SRTellContactsd(SRTCCRight right) {   // tccd/tccd.m
  static int token = NOTIFY_TOKEN_INVALID;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    notify_register_check([NSString stringWithFormat:@"com.tabonx.skyroom.contacts.%d", getpid()].UTF8String, &token);
  });
  notify_set_state(token, right);
}

static const SRTCCService kContacts = { "kTCCServiceAddressBook", "NSContactsUsageDescription", NULL, SRTellContactsd };
static const SRTCCService kPhotos = { "kTCCServicePhotos", "NSPhotoLibraryUsageDescription", NULL, NULL };
static const SRTCCService kPhotosAdd = { "kTCCServicePhotosAdd", "NSPhotoLibraryAddUsageDescription", NULL, NULL };

typedef NSString *(^SRPrivacyService)(NSString *action);   // carries it out, if there is one, and says how things are

static SRPrivacyService SRTCCPrivacy(const char *id) {
  return ^NSString *(NSString *action) {
    if (action) {
      SRTCCDecide(id, action == kGrant ? SRTCCAllowed : action == kRevoke ? SRTCCDenied : SRTCCUndetermined);
    }
    return @[ @"denied", @"not asked", @"allowed", @"limited", @"write-only" ][SRTCCCurrentRight(id)];
  };
}
// `granted`: 4 while the app is in use, 3 always
static SRPrivacyService SRLocationPrivacy(int granted) {
  return ^NSString *(NSString *action) {
    if (action) {
      SRAuthorizeLocation(action == kGrant ? granted : action == kRevoke ? 2 : 0);
    }
    int status = action == kGrant ? granted : action == kRevoke ? 2 : action ? 0 : SRLocationAuthorization();
    return status == 0 ? @"not asked" : status == 3 || status == granted ? @"allowed" : status == 4 ? @"only while in use" : @"denied";
  };
}

void SRPrivacyStart(void) {
  SRTCCRegister(&kContacts);
  SRTCCRegister(&kPhotos);
  SRTCCRegister(&kPhotosAdd);
  SREventsStart();
  NSDictionary<NSString *, SRPrivacyService> *services = @{   // named as simctl names them, where it knows them
    @"notifications": SRTCCPrivacy(SR_NOTIFICATIONS_SERVICE),
    @"microphone": SRTCCPrivacy("kTCCServiceMicrophone"),
    @"camera": SRTCCPrivacy("kTCCServiceCamera"),
    @"contacts": SRTCCPrivacy(kContacts.service),
    @"photos": SRTCCPrivacy(kPhotos.service),
    @"photos-add": SRTCCPrivacy(kPhotosAdd.service),
    @"calendar": SRTCCPrivacy(SR_CALENDAR_SERVICE),
    @"reminders": SRTCCPrivacy(SR_REMINDERS_SERVICE),
    @"location": SRLocationPrivacy(4),
    @"location-always": SRLocationPrivacy(3),
  };
  char *forgotten = getenv("SKYROOM_PRIVACY_RESET");   // xctest/daemon.m
  for (NSString *service in [@(forgotten ?: "") componentsSeparatedByString:@","]) {
    if (services[service]) {
      services[service](kReset);
    }
  }
  if (forgotten) {
    SRConditionsTellPrivacy();
  }
  unsetenv("SKYROOM_PRIVACY_RESET");
  SRSystemOn(@"privacy", ^(NSDictionary *args, SRSystemReply reply) {
    NSString *service = args[@"service"], *asked = args[@"action"], *action = nil;
    if (service && ![service isEqual:@"all"] && !services[service]) {
      reply(nil, [NSString stringWithFormat:@"There is no service %@ (all, %@)", service, [[services.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]]);
      return;
    }
    for (NSString *known in @[ kGrant, kRevoke, kReset ]) {
      action = [known isEqual:asked] ? known : action;
    }
    if (asked && !action) {
      reply(nil, [NSString stringWithFormat:@"%@ isn't grant, revoke or reset", asked]);
      return;
    }
    if (action == kReset && (!service || [service isEqual:@"all"])) {
      SRTCCForgetAll();
    }
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    for (NSString *name in [services.allKeys sortedArrayUsingSelector:@selector(compare:)]) {   // location-always last of the two
      if (!service || [service isEqual:@"all"] || [service isEqual:name]) {
        now[name] = services[name](action);
      }
    }
    if (action) {
      SRConditionsTellPrivacy();
    }
    reply(now, nil);
  });
}
