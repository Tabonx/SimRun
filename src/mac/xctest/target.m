#import "xctest.h"

// What a UI test needs of the app under test. A unit test that asks for it is told that it isn't there.

NSData *SRScreenshotOnDisplay(NSData *png, CGRect rect, double scale, NSInteger orientation) {
  return nil;
}

void SRSystem(NSString *name, NSDictionary *args, SRReply reply) {
  NSString *why = [NSString stringWithFormat:@"skyroom test doesn't support %@ for a macOS app", name];
  reply(@{ @"error": [NSError errorWithDomain:@"SkyRoom" code:1 userInfo:@{ NSLocalizedDescriptionKey: why }] });
}
