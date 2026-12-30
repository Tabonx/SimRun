// framecopy.m — see framecopy.h.
#import "framecopy.h"

@implementation SRFrameCopier {
  CVPixelBufferPoolRef _pool;
  size_t _poolW, _poolH;
}
- (void)dealloc {
  CVPixelBufferPoolRelease(_pool);
}
- (CVPixelBufferRef)copySurface:(IOSurfaceRef)s size:(CGSize)size {
  if (IOSurfaceGetPixelFormat(s) != 'BGRA') {
    return NULL;
  }
  size_t w = (size_t)size.width & ~(size_t)1, h = (size_t)size.height & ~(size_t)1;   // even, for the encoder's 4:2:0
  if (!w || !h) {
    return NULL;
  }
  if (!_pool || w != _poolW || h != _poolH) {
    if (_pool) {
      CVPixelBufferPoolRelease(_pool);
    }
    _pool = NULL;
    NSDictionary *attrs = @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey: @(w),
                             (id)kCVPixelBufferHeightKey: @(h), (id)kCVPixelBufferIOSurfacePropertiesKey: @{} };
    if (CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)attrs, &_pool) != kCVReturnSuccess) {
      return NULL;
    }
    _poolW = w;
    _poolH = h;
  }
  CVPixelBufferRef pb = NULL;
  if (CVPixelBufferPoolCreatePixelBuffer(NULL, _pool, &pb) != kCVReturnSuccess) {
    return NULL;
  }
  if (IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL) != kIOReturnSuccess) {
    CVPixelBufferRelease(pb);
    return NULL;
  }
  CVPixelBufferLockBaseAddress(pb, 0);
  const uint8_t *src = IOSurfaceGetBaseAddress(s);
  size_t srcRow = IOSurfaceGetBytesPerRow(s);
  uint8_t *dst = CVPixelBufferGetBaseAddress(pb);
  size_t dstRow = CVPixelBufferGetBytesPerRow(pb);
  h = MIN(h, IOSurfaceGetHeight(s));
  size_t row = MIN(w, IOSurfaceGetWidth(s)) * 4;
  if (srcRow == dstRow && row == srcRow) {
    memcpy(dst, src, srcRow * h);
  } else {
    for (size_t y = 0; y < h; y++) {
      memcpy(dst + y * dstRow, src + y * srcRow, row);
    }
  }
  CVPixelBufferUnlockBaseAddress(pb, 0);
  IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
  return pb;
}
@end
