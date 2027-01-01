#import "screenshot.h"
#import "private.h"
#import "mirrorwindow.h"
#import "png/png.h"
#import <CoreImage/CoreImage.h>
#import <ImageIO/ImageIO.h>

@implementation SRSession (Screenshot)
- (void)screenshotThen:(void (^)(NSData *png))done {
  [self takeScreenshot:@"public.png" scale:0 clip:CGRectNull then:^(NSData *png, double scale, NSString *why) {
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
static NSData *image_of(uint8_t *pixels, CGSize size, size_t rowBytes, NSString *type, double own, double scale, BOOL windows) {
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
    data = SRPNG(pixels, width, height, rowBytes, scale, windows);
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

// The part of the picture that `clip` leaves, or why there is none.
static NSData *part_of(uint8_t *pixels, CGSize size, size_t rowBytes, double own, NSString *type, double *scale, CGRect clip, BOOL windows, NSString **why) {
  CGRect all = { CGPointZero, size }, in = CGRectIsNull(clip) ? all : CGRectIntersection(all, CGRectIntegral(CGRectApplyAffineTransform(clip, CGAffineTransformMakeScale(own, own))));
  if (CGRectIsEmpty(in)) {
    *why = @"nothing of the screen is in the clip";
    return nil;
  }
  *scale = *scale > 0 ? MIN(*scale, own) : own;
  return image_of(pixels + (size_t)in.origin.y * rowBytes + (size_t)in.origin.x * 4, in.size, rowBytes, type, own, *scale, windows);
}

- (void)takeScreenshot:(NSString *)type scale:(double)scale clip:(CGRect)clip then:(void (^)(NSData *, double, NSString *))done {
  if (self.drawsItself) {
    [self askForPictureAs:type scale:scale clip:clip then:done];
    return;
  }
  if (!_sawFrame || !_surface) {
    done(nil, 0, @"the app hasn't shown anything yet");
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
- (void)pictureAs:(NSString *)type scale:(double)asked clip:(CGRect)clip then:(void (^)(NSData *, double, NSString *))done {
  double own = _contentScale ?: 1;
  [self notifyFrameObserver:^(IOSurfaceRef surface, CGSize size, dispatch_block_t release) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSData *data = nil;
      NSString *why = @"its frame can't be read";
      double scale = asked;
      if (IOSurfaceGetPixelFormat(surface) == 'BGRA' && IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess) {
        data = part_of(IOSurfaceGetBaseAddress(surface), size, IOSurfaceGetBytesPerRow(surface), own, type, &scale, clip, NO, &why);
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
      }
      release();
      done(data, scale, why);
    });
  }];
}

// A macOS app sends no frames: it is asked for what its windows show (protocol.h, SR_MSG_PICTURE and SR_MSG_WINDOWS).
static kern_return_t ask(mach_port_t app, int what, mach_msg_header_t *reply, mach_msg_size_t size, mach_msg_timeout_t timeout) {
  mach_port_t task = mach_task_self(), answer = MACH_PORT_NULL;
  mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &answer);
  *reply = (mach_msg_header_t){ .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE), .msgh_size = sizeof *reply,
                                .msgh_remote_port = app, .msgh_local_port = answer, .msgh_id = what };
  kern_return_t kr = mach_msg(reply, MACH_SEND_MSG | MACH_SEND_TIMEOUT | MACH_RCV_MSG | MACH_RCV_TIMEOUT, sizeof *reply, size, answer, timeout, MACH_PORT_NULL);
  mach_port_mod_refs(task, answer, MACH_PORT_RIGHT_RECEIVE, -1);
  return kr == KERN_SUCCESS && (reply->msgh_id != what || !(reply->msgh_bits & MACH_MSGH_BITS_COMPLEX)) ? MACH_RCV_INVALID_TYPE : kr;
}
BOOL SRCopyWindows(mach_port_t app, IOSurface *__strong *windows, CGRect *where, double *scale) {
  union {
    sr_windows_msg_t m;
    char buf[sizeof(sr_windows_msg_t) + MAX_TRAILER_SIZE];
  } u;
  if (ask(app, SR_MSG_WINDOWS, &u.m.h, sizeof u, 1000) != KERN_SUCCESS) {
    return NO;
  }
  IOSurface *surface = MACH_PORT_VALID(u.m.surface.name) ? CFBridgingRelease(IOSurfaceLookupFromMachPort(u.m.surface.name)) : nil;
  mach_msg_destroy(&u.m.h);
  *windows = surface;
  *where = surface ? CGRectMake(u.m.x, u.m.y, surface.width, surface.height) : CGRectNull;
  *scale = u.m.scale;
  return YES;
}
static NSDictionary *ask_for_picture(mach_port_t app) {
  union {
    sr_script_msg_t m;
    char buf[sizeof(sr_script_msg_t) + MAX_TRAILER_SIZE];
  } u;
  kern_return_t kr = ask(app, SR_MSG_PICTURE, &u.m.h, sizeof u, 5000);
  NSDictionary *picture = nil;
  if (kr == KERN_SUCCESS && u.m.data.type == MACH_MSG_OOL_DESCRIPTOR) {
    picture = [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:u.m.data.address length:u.m.data.size] options:0 format:NULL error:NULL];
    mach_msg_destroy(&u.m.h);
  }
  return picture ?: @{ @"error": kr == MACH_RCV_TIMED_OUT ? @"the app didn't answer within 5 s" : @"the app has ended" };
}
- (mach_port_t)copyAppPort {
  if (_scriptPort) {
    mach_port_mod_refs(mach_task_self(), _scriptPort, MACH_PORT_RIGHT_SEND, 1);
  }
  return _scriptPort;
}
- (void)askForPictureAs:(NSString *)type scale:(double)asked clip:(CGRect)clip then:(void (^)(NSData *, double, NSString *))done {
  mach_port_t app = self.copyAppPort;
  if (!app) {
    done(nil, 0, @"the app hasn't finished launching");
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    NSDictionary *picture = ask_for_picture(app);
    mach_port_deallocate(mach_task_self(), app);
    NSMutableData *pixels = [picture[@"pixels"] mutableCopy];
    double width = [picture[@"width"] doubleValue], height = [picture[@"height"] doubleValue], scale = asked;
    NSString *why = picture[@"error"];
    NSData *image = why ? nil : part_of(pixels.mutableBytes, CGSizeMake(width, height), (size_t)width * 4, [picture[@"scale"] doubleValue], type, &scale, clip, YES, &why);
    done(image, scale, why);
  });
}

static NSData *preview_of(IOSurface *windows, double height) {
  static CIContext *context;
  static dispatch_once_t once;
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  dispatch_once(&once, ^{
    context = [CIContext contextWithOptions:@{ kCIContextWorkingColorSpace: (__bridge id)srgb, kCIContextCacheIntermediates: @NO }];
  });
  double scale = MIN(height / windows.height, 1);
  CGRect all = CGRectMake(0, 0, MAX(round(windows.width * scale), 1), MAX(round(windows.height * scale), 1));
  CIImage *behind = [CIImage imageWithColor:[CIColor colorWithRed:SR_BEHIND green:SR_BEHIND blue:SR_BEHIND]];
  CIImage *image = [[CIImage imageWithIOSurface:(__bridge IOSurfaceRef)windows] imageByApplyingTransform:CGAffineTransformMakeScale(scale, scale) highQualityDownsample:YES];
  NSData *jpeg = [context JPEGRepresentationOfImage:[[image imageByCompositingOverImage:behind] imageByCroppingToRect:all] colorSpace:srgb options:@{}];
  CGColorSpaceRelease(srgb);
  return jpeg;
}
- (void)takePreview:(double)height then:(void (^)(NSData *, NSString *))done {
  mach_port_t app = self.copyAppPort;
  if (!app) {
    done(nil, nil);
    return;
  }
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
    IOSurface *windows = nil;
    CGRect where;
    double scale = 0;
    BOOL answers = SRCopyWindows(app, &windows, &where, &scale);
    mach_port_deallocate(mach_task_self(), app);
    NSData *jpeg = windows ? preview_of(windows, height) : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      if (jpeg && ![jpeg isEqual:self->_preview]) {
        self->_preview = jpeg;
        self->_drawnAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
      }
      done(jpeg, !answers ? @"the app doesn't answer" : !scale ? @"the window server gives no picture of its windows" : nil);
    });
  });
}
@end
