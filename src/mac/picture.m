// picture.m — a picture of the app's windows for SkyRoom (protocol.h, SR_MSG_PICTURE): what the window server has composed of them, or why
// there is none. Off the main thread, which may hang.
#import "mac.h"
#include "protocol.h"

extern int SLSMainConnectionID(void);
extern CFArrayRef SLSHWCaptureWindowList(int cid, const uint32_t *windows, int count, uint32_t options);   // one image of them all, without shadows

// What no window covers: a picture has no transparent parts, and neither black nor white would tell it from a window.
static const CGFloat kBehind = 0.5;

// `part` of it, in points from its upper left corner
static NSDictionary *Opaque(CGImageRef image, double scale, CGRect part) {
  size_t width = lround(part.size.width * scale), height = lround(part.size.height * scale);
  NSMutableData *pixels = [NSMutableData dataWithLength:width * height * 4];
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * 4, srgb, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst);
  CGRect all = CGRectMake(0, 0, width, height);
  CGContextSetRGBFillColor(context, kBehind, kBehind, kBehind, 1);
  CGContextFillRect(context, all);
  if (image) {
    CGContextDrawImage(context, CGRectMake(-part.origin.x * scale, height + part.origin.y * scale - CGImageGetHeight(image), CGImageGetWidth(image), CGImageGetHeight(image)), image);   // it is in the colors of the display
  }
  CGContextRelease(context);
  CGColorSpaceRelease(srgb);
  return @{ @"pixels": pixels, @"width": @(width), @"height": @(height), @"scale": @(scale) };
}

static NSDictionary *Capture(CGRect part) {
  for (int i = 0; i < 5; i++) {
    CGRect around;
    NSArray<NSNumber *> *windows = SRMacWindowsInFront(&around);
    if (!windows.count && !CGRectIsNull(part)) {
      return Opaque(NULL, NSScreen.screens.firstObject.backingScaleFactor, part);
    }
    if (!windows.count) {
      return @{ @"error": NSApp.hidden ? @"the app is hidden" : @"no window is open" };
    }
    uint32_t numbers[windows.count];
    for (NSUInteger k = 0; k < windows.count; k++) {
      numbers[k] = windows[k].unsignedIntValue;
    }
    NSArray *images = CFBridgingRelease(SLSHWCaptureWindowList(SLSMainConnectionID(), numbers, (int)windows.count, 0));
    CGImageRef image = (__bridge CGImageRef)images.firstObject;
    double scale = image ? CGImageGetWidth(image) / around.size.width : 0;
    if (scale > 0 && fabs(CGImageGetHeight(image) - around.size.height * scale) < 1) {   // else a window has moved meanwhile
      return Opaque(image, scale, CGRectIsNull(part) ? (CGRect){ .size = around.size } : CGRectOffset(part, -around.origin.x, -around.origin.y));
    }
    usleep(50000);
  }
  return @{ @"error": @"the window server gives no picture of its windows: one reaches over the edge of the display or doesn't stop moving" };
}

NSDictionary *SRMacTestPicture(CGRect r) {
  NSDictionary *picture = Capture(CGRectIsEmpty(r) ? CGDisplayBounds(CGMainDisplayID()) : r);
  if (picture[@"error"]) {
    return picture;
  }
  size_t width = [picture[@"width"] unsignedLongValue], height = [picture[@"height"] unsignedLongValue];
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGDataProviderRef pixels = CGDataProviderCreateWithCFData((__bridge CFDataRef)picture[@"pixels"]);
  CGImageRef image = CGImageCreate(width, height, 8, 32, width * 4, srgb, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst, pixels, NULL, NO, kCGRenderingIntentDefault);
  NSData *png = [[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
  CGImageRelease(image);
  CGDataProviderRelease(pixels);
  CGColorSpaceRelease(srgb);
  return @{ @"png": png, @"scale": picture[@"scale"] };
}

void SRMacPicture(mach_port_t reply) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSData *d = [NSPropertyListSerialization dataWithPropertyList:Capture(CGRectNull) format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    sr_script_msg_t m = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | MACH_MSGH_BITS_COMPLEX, .msgh_size = sizeof m, .msgh_remote_port = reply, .msgh_id = SR_MSG_PICTURE },
                          .b.msgh_descriptor_count = 1,
                          .data = { .address = (void *)d.bytes, .size = (mach_msg_size_t)d.length, .copy = MACH_MSG_VIRTUAL_COPY, .type = MACH_MSG_OOL_DESCRIPTOR } };
    if (mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 5000, MACH_PORT_NULL) != KERN_SUCCESS) {
      mach_msg_destroy(&m.h);
    }
  });
}
