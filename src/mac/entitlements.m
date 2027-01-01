#import "mac.h"
#include <Security/Security.h>
#include <bsm/libbsm.h>

// The copy that runs has none of the app's entitlements, for macOS kills an app that has one of Apple's without its signature. Whoever
// asks in the app's process gets those that the app itself has. Services of macOS go on seeing the copy.

extern int csops(pid_t process, unsigned int what, void *buffer, size_t size);
extern int csops_audittoken(pid_t process, unsigned int what, void *buffer, size_t size, audit_token_t *token);
enum { kEntitlements = 7, kEntitlementsDER = 16 };   // CS_OPS_ENTITLEMENTS_BLOB, CS_OPS_DER_ENTITLEMENTS_BLOB

static NSDictionary *gSignature;   // of the app, what SRMacCopy() has kept of it
static NSString *gExecutable;

void SRMacTakeEntitlements(void) {
  NSString *kept = [@(getenv("SKYROOM_RUN")) stringByAppendingPathComponent:@"signature"], *taken = [kept stringByAppendingString:@"-taken"];
  // for the app and its exit tests, not for a program that it starts
  if (!rename(kept.fileSystemRepresentation, taken.fileSystemRepresentation) || getenv("SWT_EXIT_TEST_ID")) {
    gSignature = [NSDictionary dictionaryWithContentsOfFile:taken];
  }
  gExecutable = NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath;
}
NSDictionary *SRMacEntitlements(void) {
  return gSignature[(__bridge id)kSecCodeInfoEntitlementsDict];
}

// As the kernel answers: the whole blob, or its length if the buffer is too small for it.
static BOOL Answers(pid_t process, unsigned int what, void *buffer, size_t size, int *result) {
  NSString *kind = what == kEntitlements ? @"entitlements" : what == kEntitlementsDER ? @"entitlements-DER" : nil;
  NSData *blob = kind && (!process || process == getpid()) ? gSignature[kind] : nil;
  if (!blob || !buffer || size < 8) {
    return NO;
  }
  *result = size < blob.length ? -1 : 0;
  memcpy(buffer, blob.bytes, *result ? 8 : blob.length);
  errno = *result ? ERANGE : 0;
  return YES;
}
static int Asked(pid_t process, unsigned int what, void *buffer, size_t size) {
  int result;
  return Answers(process, what, buffer, size, &result) ? result : csops(process, what, buffer, size);
}
static int AskedWithToken(pid_t process, unsigned int what, void *buffer, size_t size, audit_token_t *token) {
  int result;
  return Answers(process, what, buffer, size, &result) ? result : csops_audittoken(process, what, buffer, size, token);
}
SR_INTERPOSE(Asked, csops)
SR_INTERPOSE(AskedWithToken, csops_audittoken)

// SecCode reads the copy on disk.
static OSStatus Information(SecStaticCodeRef code, SecCSFlags flags, CFDictionaryRef *information) {
  OSStatus status = SecCodeCopySigningInformation(code, flags, information);
  NSURL *executable = status || !*information ? nil : (__bridge NSURL *)CFDictionaryGetValue(*information, kSecCodeInfoMainExecutable);
  if (gSignature && [executable.path.stringByResolvingSymlinksInPath isEqual:gExecutable]) {
    NSMutableDictionary *whole = [CFBridgingRelease(*information) mutableCopy];
    [whole addEntriesFromDictionary:gSignature];
    *information = CFBridgingRetain(whole);
  }
  return status;
}
SR_INTERPOSE(Information, SecCodeCopySigningInformation)
