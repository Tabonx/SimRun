#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>
#include <arpa/inet.h>
#include <errno.h>
#include "keychain.h"
#import "keychain/secitem.h"
#import "app.h"

int csops(pid_t pid, unsigned int ops, void *addr, size_t size);
#define CS_OPS_ENTITLEMENTS_BLOB 7

static NSDictionary *read_entitlements(void) {
  // simulator builds: Xcode embeds the entitlements as an XML plist in __TEXT,__entitlements (the ad-hoc signature
  // carries none); device-style signing puts them in the code signature's entitlements blob
  unsigned long size = 0;
  const uint8_t *p = getsectiondata(dlsym(RTLD_MAIN_ONLY, "_mh_execute_header"), "__TEXT", "__entitlements", &size);
  NSData *xml = p && size ? [NSData dataWithBytes:p length:size] : nil;
  if (!xml) {
    uint32_t hdr[2] = {0};
    if (csops(getpid(), CS_OPS_ENTITLEMENTS_BLOB, hdr, sizeof hdr) == -1 && errno == ERANGE) {
      uint32_t len = ntohl(hdr[1]);
      NSMutableData *blob = len > 8 && len < (1 << 20) ? [NSMutableData dataWithLength:len] : nil;
      if (blob && csops(getpid(), CS_OPS_ENTITLEMENTS_BLOB, blob.mutableBytes, len) == 0) {
        xml = [blob subdataWithRange:NSMakeRange(8, len - 8)];
      }
    }
  }
  id e = xml ? [NSPropertyListSerialization propertyListWithData:xml options:0 format:NULL error:NULL] : nil;
  return [e isKindOfClass:NSDictionary.class] ? e : nil;
}

void SRKeychainStart(void) {
  if (SRProcessRole() == SRRoleExtension && [NSBundle.mainBundle.bundleIdentifier hasPrefix:@"com.apple.WebKit."]) {
    return;
  }
  const char *data = getenv("SKYROOM_SHARED");   // not HOME: an extension has one of its own
  if (!data) {
    fprintf(stderr, "[keychain] no SKYROOM_SHARED: SecItem calls go to securityd\n");
    return;
  }
  SRKeychainOpen([@(data) stringByAppendingPathComponent:@SRKC_FILE], read_entitlements());
}
