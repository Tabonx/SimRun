#import "screenshot.h"
#import "private.h"
#import "mirrorwindow.h"
#import "png/png.h"
#import <ImageIO/ImageIO.h>

@implementation SRSession (Screenshot)
- (void)screenshotThen:(void (^)(NSData *png))done {
  [self takeScreenshot:@"public.png" scale:_contentScale ?: 1 clip:CGRectNull then:^(NSData *png) {
    dispatch_async(dispatch_get_main_queue(), ^{
      if (png) {
        done(png);
      } else {
        [self->_window say:@"No picture yet"];
      }
    });
  }];
}
- (void)copyScreenshot {
  [self screenshotThen:^(NSData *png) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setData:png forType:NSPasteboardTypePNG];
    [self->_window say:@"Screenshot copied"];
  }];
}
- (void)saveScreenshot {
  NSDate *taken = [NSDate date];
  [self screenshotThen:^(NSData *png) {
    if (self->_window.attachedSheet) {
      return;
    }
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"yyyy-MM-dd 'at' HH.mm.ss";
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.identifier = @"Screenshot";   // the last folder is its own, not that of an app's picker
    panel.nameFieldStringValue = [NSString stringWithFormat:@"%@ %@.png", self->_title, [f stringFromDate:taken]];
    [panel beginSheetModalForWindow:self->_window completionHandler:^(NSModalResponse response) {
      NSError *error = nil;
      if (response == NSModalResponseOK && ![png writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) {
        [panel orderOut:nil];
        [[NSAlert alertWithError:error] beginSheetModalForWindow:self->_window completionHandler:nil];
      }
    }];
  }];
}

static CGContextRef bitmap(void *pixels, size_t width, size_t height, size_t rowBytes) {
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(pixels, width, height, 8, rowBytes, srgb, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst);
  CGColorSpaceRelease(srgb);
  return context;
}
static NSData *image_of(uint8_t *pixels, CGSize size, size_t rowBytes, NSString *type, double own, double scale) {
  size_t width = size.width, height = size.height, n = lround(own / scale);
  uint8_t *small = NULL;
  if (n > 1 && fabs(own / scale - n) < 0.01) {
    small = SRShrunk(pixels, width, height, rowBytes, n);
    width /= n;
    height /= n;
  } else if (scale < own) {
    CGContextRef full = bitmap(pixels, width, height, rowBytes);
    CGImageRef image = CGBitmapContextCreateImage(full);
    CGContextRelease(full);
    width = MAX(lround(width * scale / own), 1);
    height = MAX(lround(height * scale / own), 1);
    small = calloc(width * height, 4);
    CGContextRef context = bitmap(small, width, height, width * 4);
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
    CGContextRelease(context);
    CGImageRelease(image);
  }
  if (small) {
    pixels = small;
    rowBytes = width * 4;
  }
  NSData *data;
  if ([type isEqualToString:@"public.png"]) {
    data = SRPNG(pixels, width, height, rowBytes, scale);
  } else {
    CGContextRef context = bitmap(pixels, width, height, rowBytes);
    CGImageRef image = CGBitmapContextCreateImage(context);
    NSMutableData *encoded = [NSMutableData data];
    CGImageDestinationRef file = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)encoded, (__bridge CFStringRef)type, 1, NULL);
    CGImageDestinationAddImage(file, image, NULL);
    data = CGImageDestinationFinalize(file) ? encoded : nil;
    CFRelease(file);
    CGImageRelease(image);
    CGContextRelease(context);
  }
  free(small);
  return data;
}

- (void)takeScreenshot:(NSString *)type scale:(double)scale clip:(CGRect)clip then:(void (^)(NSData *))done {
  if (!_sawFrame || !_surface) {
    done(nil);
    return;
  }
  double drawnAgo = (clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - _drawnAt) / (double)NSEC_PER_MSEC, wait = SR_UNWATCHED_INTERVAL + 10 - drawnAgo;
  if (!self.showsFrames && wait > 0) {   // the app may be holding back a newer frame
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
      [self pictureAs:type scale:scale clip:clip then:done];
    });
    return;
  }
  [self pictureAs:type scale:scale clip:clip then:done];
}
- (void)pictureAs:(NSString *)type scale:(double)scale clip:(CGRect)clip then:(void (^)(NSData *))done {
  double own = _contentScale ?: 1;
  [self notifyFrameObserver:^(IOSurfaceRef surface, CGSize size, dispatch_block_t release) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSData *data = nil;
      CGRect all = { CGPointZero, size }, in = CGRectIsNull(clip) ? all : CGRectIntersection(all, CGRectIntegral(CGRectApplyAffineTransform(clip, CGAffineTransformMakeScale(own, own))));
      if (!CGRectIsEmpty(in) && IOSurfaceGetPixelFormat(surface) == 'BGRA' && IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess) {
        size_t rowBytes = IOSurfaceGetBytesPerRow(surface);
        uint8_t *first = (uint8_t *)IOSurfaceGetBaseAddress(surface) + (size_t)in.origin.y * rowBytes + (size_t)in.origin.x * 4;
        data = image_of(first, in.size, rowBytes, type, own, scale);
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
      }
      release();
      done(data);
    });
  }];
}
@end
