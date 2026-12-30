// simdevice.m — see simdevice.h.
#import "simdevice.h"
#import <IOSurface/IOSurfaceObjC.h>
#include <dlfcn.h>

enum { kBooting = 2, kShuttingDown = 4 };

// ---- CoreSimulator.framework, which comes with Xcode
@interface NSObject (SRCoreSimulator)
+ (id)sharedServiceContextForDeveloperDir:(NSString *)dir error:(NSError **)error;   // nil: the selected Xcode's
- (id)deviceSetWithPath:(NSString *)path error:(NSError **)error;
- (NSDictionary<NSUUID *, id> *)devicesByUDID;
- (unsigned long long)state;
- (BOOL)shutdownWithError:(NSError **)error;
- (id)io;
- (NSArray *)ioPorts;
- (id)descriptor;
- (IOSurface *)maskedFramebufferSurface;   // with the screen's round corners
@end

@implementation SRSimDevice {
  id _device;
  uint64_t _shown;   // the surface and its contents that the last picture was of
}
+ (instancetype)deviceOf:(NSDictionary *)simulator error:(NSString **)error {
  dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW);
  NSError *e = nil;
  id context = [NSClassFromString(@"SimServiceContext") sharedServiceContextForDeveloperDir:nil error:&e];
  id device = [[context deviceSetWithPath:simulator[@"set"] error:&e] devicesByUDID][[[NSUUID alloc] initWithUUIDString:simulator[@"udid"]]];
  if (!device) {
    *error = e.localizedDescription ?: @"CoreSimulator doesn't know this simulator";
    return nil;
  }
  SRSimDevice *d = [self new];
  d->_device = device;
  return d;
}

- (BOOL)booting {
  return [_device state] == kBooting;
}
- (BOOL)shuttingDown {
  return [_device state] == kShuttingDown;
}

- (CGImageRef)newPictureOfHeight:(size_t)height unchanged:(BOOL *)unchanged {
  IOSurface *screen = nil;
  for (id port in [[_device io] ioPorts]) {   // the screen, and those that may be connected to it, such as CarPlay's
    id display = [port descriptor];
    IOSurface *s = [display respondsToSelector:@selector(maskedFramebufferSurface)] ? [display maskedFramebufferSurface] : nil;
    screen = s && (!screen || s.allocationSize > screen.allocationSize) ? s : screen;
  }
  IOSurfaceRef surface = (__bridge IOSurfaceRef)screen;
  uint64_t now = surface ? (uint64_t)IOSurfaceGetID(surface) << 32 | IOSurfaceGetSeed(surface) : 0;
  *unchanged = surface && now == _shown;
  if (!surface || *unchanged || IOSurfaceGetPixelFormat(surface) != 'BGRA' || IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL)) {
    return NULL;
  }
  size_t w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface), stride = IOSurfaceGetBytesPerRow(surface);
  CGColorSpaceRef colors = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGBitmapInfo format = (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little;
  CGDataProviderRef pixels = CGDataProviderCreateWithData(NULL, IOSurfaceGetBaseAddress(surface), stride * h, NULL);
  CGImageRef whole = CGImageCreate(w, h, 8, 32, stride, colors, format, pixels, NULL, YES, kCGRenderingIntentDefault);
  size_t width = MAX(w * height / h, 1);
  CGContextRef small = CGBitmapContextCreate(NULL, width, height, 8, 0, colors, format);
  CGContextSetInterpolationQuality(small, kCGInterpolationMedium);
  CGContextDrawImage(small, CGRectMake(0, 0, width, height), whole);
  CGImageRef picture = CGBitmapContextCreateImage(small);
  CGContextRelease(small);
  CGImageRelease(whole);
  CGDataProviderRelease(pixels);
  CGColorSpaceRelease(colors);
  IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
  _shown = now;
  return picture;
}

- (NSString *)shutDown {
  NSError *e = nil;
  return [_device shutdownWithError:&e] ? nil : e.localizedDescription ?: @"It can't be shut down";
}
@end
