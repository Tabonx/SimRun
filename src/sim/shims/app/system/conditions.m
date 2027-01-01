// conditions — tells SkyRoom what an app runs under, when it starts and when that changes (protocol.h SR_MSG_CONDITIONS).
#import <Foundation/Foundation.h>
#import "app.h"
#include "protocol.h"
#import "system/system.h"

void SRConditionsTell(NSString *what, id value) {
  mach_port_t skyroom = SRSessionPort();
  if (!skyroom || !SRModuleOn(SRModuleSystem)) {
    return;
  }
  NSData *d = [NSPropertyListSerialization dataWithPropertyList:@{ what: value } format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
  sr_script_msg_t m = sr_script_msg(SR_MSG_CONDITIONS, skyroom, MACH_MSG_TYPE_COPY_SEND, d.bytes, d.length);
  mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL);
}

void SRConditionsTellPrivacy(void) {
  dispatch_async(dispatch_get_main_queue(), ^{
    SRSystemPerform(@"privacy", @{}, ^(id value, NSString *error) {
      SRConditionsTell(@"privacy", value);
    });
  });
}
