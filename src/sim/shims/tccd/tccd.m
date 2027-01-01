// tccd.dylib — loaded into the runtime's own contactsd and assetsd (simns inserts it: SIMNS_DAEMON_INSERT), which ask
// tccd whether the app they serve may use the contacts or the photos. They are told that it may: an app that may not
// has been told so in its own process (app/tcc), and doesn't get this far. An app that may use only the contacts the
// user chose says so by a notification's state (app/system/privacy.m), and contactsd gives it no others.
// assetsd also checks the type of each photo.
//
// calaccessd and remindd are the app's own (simns/daemons.h). EventKit has them ask for the app, so they are told what the
// app was told (app/tcc/tcc.m).
#include <notify.h>
#include <unistd.h>
#import "common.h"
#include "server.h"

static BOOL limited(pid_t app) {
  uint64_t right = 0;
  int token;
  if (app && !notify_register_check([NSString stringWithFormat:@"com.tabonx.skyroom.contacts.%d", app].UTF8String, &token)) {
    notify_get_state(token, &right);
    notify_cancel(token);
  }
  return right == SRTCCLimited;
}

static SRTCCRight decided(NSString *service, NSString *container) {
  NSString *file = [container stringByAppendingPathComponent:@"Library/SkyRoom/Permissions.plist"];
  NSString *decision = [NSDictionary dictionaryWithContentsOfFile:file][service];
  return !decision ? SRTCCUndetermined : [decision isEqual:@"allowed"] ? SRTCCAllowed : [decision isEqual:@"write-only"] ? SRTCCWriteOnly : SRTCCDenied;
}

// remindd keeps the reminders in an app group's container, which would be the same for all: it gets one in its home.
extern char *container_create_or_lookup_app_group_path_by_app_group_identifier(const char *group, uint64_t *error);
static char *group_path(const char *group, uint64_t *error) {
  if (!getenv("SKYROOM_CONTAINER")) {
    return container_create_or_lookup_app_group_path_by_app_group_identifier(group, error);
  }
  char *path;
  asprintf(&path, "%s/Groups/%s", getenv("HOME"), group);
  mkpath_np(path, 0755);
  return path;
}
__attribute__((used, section("__DATA,__interpose"))) static struct {
  const void *new, *old;
} interposers[] = {
  { (const void *)group_path, (const void *)container_create_or_lookup_app_group_path_by_app_group_identifier },
};

__attribute__((constructor)) static void Init(void) {
  SRTypesStart();
  const char *container = getenv("SKYROOM_CONTAINER");
  SRTCCServe(^(NSString *service, BOOL ask, xpc_object_t message, SRTCCDone done) {
    if (container && SRTCCSubject(message)) {
      done(decided(service, @(container)), NULL);
      return;
    }
    done([service isEqual:@"kTCCServiceAddressBook"] && limited(SRTCCSubject(message)) ? SRTCCLimited : SRTCCAllowed, NULL);
  });
}
