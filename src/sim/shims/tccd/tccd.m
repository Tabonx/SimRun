// tccd.dylib — loaded into the runtime's own contactsd and assetsd (simns inserts it: SIMNS_DAEMON_INSERT), which ask
// tccd whether the app they serve may use the contacts or the photos. They are told that it may: an app that may not
// has been told so in its own process (app/tcc), and doesn't get this far.
// assetsd also checks the type of each photo.
#import "common.h"
#include "server.h"

__attribute__((constructor)) static void Init(void) {
  SRTypesStart();
  SRTCCServe(^(NSString *service, BOOL ask, xpc_object_t message, SRTCCDone done) {
    done(SRTCCAllowed, NULL);
  });
}
