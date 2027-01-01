// picture.m — pictures of the app's windows for SkyRoom (protocol.h, SR_MSG_PICTURE and SR_MSG_WINDOWS): what the window server has composed
// of them, or why there is none. Off the main thread, which may hang.
#import "mac.h"
#include "protocol.h"
#import <IOSurface/IOSurface.h>

extern int SLSMainConnectionID(void);
extern CFArrayRef SLSHWCaptureWindowList(int cid, const uint32_t *windows, int count, uint32_t options);   // one image of them all, without shadows
extern CFTypeRef CGImageGetProperty(CGImageRef image, CFStringRef key);
extern const CFStringRef kCGImagePropertyIOSurface;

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

// Nil if a window has moved meanwhile or, with the rectangle around all of them, reaches over the edge of the display.
static CGImageRef CopyImage(NSArray<NSNumber *> *windows, CGRect around, double *scale) CF_RETURNS_RETAINED {
  uint32_t numbers[windows.count];
  for (NSUInteger i = 0; i < windows.count; i++) {
    numbers[i] = windows[i].unsignedIntValue;
  }
  NSArray *images = CFBridgingRelease(SLSHWCaptureWindowList(SLSMainConnectionID(), numbers, (int)windows.count, 0));
  CGImageRef image = (__bridge CGImageRef)images.firstObject;
  *scale = image ? CGImageGetWidth(image) / around.size.width : 0;
  return *scale > 0 && fabs(CGImageGetHeight(image) - around.size.height * *scale) < 1 ? CGImageRetain(image) : NULL;
}

static NSDictionary *Capture(CGRect part) {
  for (int i = 0; i < 5; i++) {
    CGRect around, shown;
    NSArray<NSNumber *> *windows = SRMacWindowsInFront(&around, &shown);
    if (!windows.count && !CGRectIsNull(part)) {
      return Opaque(NULL, NSScreen.screens.firstObject.backingScaleFactor, part);
    }
    if (!windows.count) {
      return @{ @"error": NSApp.hidden ? @"the app is hidden" : @"no window is open" };
    }
    double scale;
    CGImageRef image = CopyImage(windows, around, &scale);
    if (image) {
      NSDictionary *picture = Opaque(image, scale, CGRectIsNull(part) ? (CGRect){ .size = around.size } : CGRectOffset(part, -around.origin.x, -around.origin.y));
      CGImageRelease(image);
      return picture;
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
    sr_script_msg_t m = sr_script_msg(SR_MSG_PICTURE, reply, MACH_MSG_TYPE_MOVE_SEND_ONCE, d.bytes, d.length);
    if (mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 5000, MACH_PORT_NULL) != KERN_SUCCESS) {
      mach_msg_destroy(&m.h);
    }
  });
}

void SRMacSendWindows(mach_port_t reply) {
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    CGRect around, shown;
    NSArray<NSNumber *> *windows = SRMacWindowsInFront(&around, &shown);
    double scale = 1;
    CGImageRef image = windows.count ? CopyImage(windows, shown, &scale) : NULL;
    IOSurfaceRef surface = image ? (IOSurfaceRef)CGImageGetProperty(image, kCGImagePropertyIOSurface) : NULL;
    sr_windows_msg_t m = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_MOVE_SEND_ONCE, 0) | MACH_MSGH_BITS_COMPLEX, .msgh_size = sizeof m, .msgh_remote_port = reply, .msgh_id = SR_MSG_WINDOWS },
                           .b.msgh_descriptor_count = 1,
                           .surface = { .name = surface ? IOSurfaceCreateMachPort(surface) : MACH_PORT_NULL, .disposition = MACH_MSG_TYPE_MOVE_SEND, .type = MACH_MSG_PORT_DESCRIPTOR },
                           .x = surface ? (int32_t)lround(shown.origin.x * scale) : 0, .y = surface ? (int32_t)lround(shown.origin.y * scale) : 0,
                           .scale = windows.count && !surface ? 0 : scale };
    if (mach_msg(&m.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof m, 0, MACH_PORT_NULL, 1000, MACH_PORT_NULL) != KERN_SUCCESS) {
      mach_msg_destroy(&m.h);
    }
    CGImageRelease(image);
  });
}
