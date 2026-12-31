#import "screenshot.h"
#import "private.h"
#import "mirrorwindow.h"
#import "png/png.h"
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

// A macOS app sends no frames: it is asked for a picture of its windows (protocol.h, SR_MSG_PICTURE).
static NSDictionary *ask_for_picture(mach_port_t app) {
  mach_port_t task = mach_task_self(), answer = MACH_PORT_NULL;
  mach_port_allocate(task, MACH_PORT_RIGHT_RECEIVE, &answer);
  union {
    mach_msg_header_t h;
    sr_script_msg_t m;
    char buf[sizeof(sr_script_msg_t) + MAX_TRAILER_SIZE];
  } u = { .h = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE), .msgh_size = sizeof u.h, .msgh_remote_port = app, .msgh_local_port = answer,
                 .msgh_id = SR_MSG_PICTURE } };
  kern_return_t kr = mach_msg(&u.h, MACH_SEND_MSG | MACH_SEND_TIMEOUT | MACH_RCV_MSG | MACH_RCV_TIMEOUT, sizeof u.h, sizeof u, answer, 5000, MACH_PORT_NULL);
  NSDictionary *picture = nil;
  if (kr == KERN_SUCCESS && u.h.msgh_id == SR_MSG_PICTURE && u.h.msgh_bits & MACH_MSGH_BITS_COMPLEX && u.m.data.type == MACH_MSG_OOL_DESCRIPTOR) {
    picture = [NSPropertyListSerialization propertyListWithData:[NSData dataWithBytes:u.m.data.address length:u.m.data.size] options:0 format:NULL error:NULL];
    mach_msg_destroy(&u.h);
  }
  mach_port_mod_refs(task, answer, MACH_PORT_RIGHT_RECEIVE, -1);
  return picture ?: @{ @"error": kr == MACH_RCV_TIMED_OUT ? @"the app didn't answer within 5 s" : @"the app has ended" };
}
- (void)askForPictureAs:(NSString *)type scale:(double)asked clip:(CGRect)clip then:(void (^)(NSData *, double, NSString *))done {
  if (!_scriptPort) {
    done(nil, 0, @"the app hasn't finished launching");
    return;
  }
  mach_port_t app = _scriptPort;
  mach_port_mod_refs(mach_task_self(), app, MACH_PORT_RIGHT_SEND, 1);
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
@end
