// screenshot.m — a test's screenshot as testmanagerd takes it: a part of the portrait display, with the orientation it is seen in.
#import "xctest.h"
#import <UIKit/UIKit.h>
#import <ImageIO/ImageIO.h>

NSData *SRScreenshotOnDisplay(NSData *png, CGRect rect, double scale, NSInteger orientation) {
  if (CGRectIsNull(rect) && orientation <= UIInterfaceOrientationPortrait) {
    return png;
  }
  CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)png, NULL);
  CGImageRef picture = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
  if (!picture) {
    return nil;
  }
  CGFloat width = CGImageGetWidth(picture), height = CGImageGetHeight(picture);
  BOOL landscape = UIInterfaceOrientationIsLandscape(orientation);
  CGFloat displayWidth = landscape ? height : width, displayHeight = landscape ? width : height;
  CGFloat left = 0, top = 0, right = displayWidth, bottom = displayHeight;
  if (!CGRectIsNull(rect)) {   // whole pixels, an even number of them and at least two
    left = floor(CGRectGetMinX(rect) * scale);
    top = floor(CGRectGetMinY(rect) * scale);
    right = left + MAX(2, 2 * floor((floor(CGRectGetMaxX(rect) * scale) - left) / 2));
    bottom = top + MAX(2, 2 * floor((floor(CGRectGetMaxY(rect) * scale) - top) / 2));
  }
  CGContextRef context = CGBitmapContextCreate(NULL, right - left, bottom - top, 8, 0, CGImageGetColorSpace(picture),
                                               kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
  CGContextTranslateCTM(context, -left, bottom - displayHeight);
  int exif = 1;
  switch (orientation) {
    case UIInterfaceOrientationPortraitUpsideDown:
      CGContextConcatCTM(context, CGAffineTransformMake(-1, 0, 0, -1, displayWidth, displayHeight));
      exif = kCGImagePropertyOrientationDown;
      break;
    case UIInterfaceOrientationLandscapeRight:
      CGContextConcatCTM(context, CGAffineTransformMake(0, -1, 1, 0, 0, displayHeight));
      exif = kCGImagePropertyOrientationLeft;
      break;
    case UIInterfaceOrientationLandscapeLeft:
      CGContextConcatCTM(context, CGAffineTransformMake(0, 1, -1, 0, displayWidth, 0));
      exif = kCGImagePropertyOrientationRight;
      break;
    default:
      break;
  }
  CGContextSetInterpolationQuality(context, kCGInterpolationNone);
  CGContextDrawImage(context, CGRectMake(0, 0, width, height), picture);
  CGImageRef part = CGBitmapContextCreateImage(context);
  NSMutableData *data = [NSMutableData data];
  CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.png"), 1, NULL);
  CGImageDestinationAddImage(destination, part, (__bridge CFDictionaryRef)@{ (id)kCGImagePropertyOrientation: @(exif) });
  BOOL written = CGImageDestinationFinalize(destination);
  CFRelease(destination);
  CGImageRelease(part);
  CGContextRelease(context);
  CGImageRelease(picture);
  CFRelease(source);
  return written ? data : nil;
}
