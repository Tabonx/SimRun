// tccd.dylib — loaded into the runtime's own contactsd and assetsd (simns inserts it: SIMNS_DAEMON_INSERT), which ask
// tccd whether the app they serve may use the contacts or the photos. They are told that it may: an app that may not
// has been told so in its own process (app/tcc), and doesn't get this far. An app that may use only the contacts the
// user chose says so by a notification's state (app/system/privacy.m), and contactsd gives it no others.
// assetsd also checks the type of each photo.
#include <notify.h>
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

__attribute__((constructor)) static void Init(void) {
  SRTypesStart();
  SRTCCServe(^(NSString *service, BOOL ask, xpc_object_t message, SRTCCDone done) {
    done([service isEqual:@"kTCCServiceAddressBook"] && limited(SRTCCSubject(message)) ? SRTCCLimited : SRTCCAllowed, NULL);
  });
}
