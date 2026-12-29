// pictures.m — see pictures.h.
#import "pictures.h"
#import "../diff.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <Foundation/NSGeometry.h>
#import <ImageIO/ImageIO.h>

static CGImageRef Read(NSString *path, size_t longest) CF_RETURNS_RETAINED {   // longest: 0 for all its pixels
  CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
  if (!source) {
    return NULL;
  }
  NSDictionary *small = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(longest) };
  CGImageRef image = longest ? CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)small) : CGImageSourceCreateImageAtIndex(source, 0, NULL);
  CFRelease(source);
  return image;
}

static BOOL Write(CGContextRef context, NSString *path) {
  CGImageRef image = CGBitmapContextCreateImage(context);
  BOOL written = SRWriteImage(image, path);
  CGImageRelease(image);
  return written;
}

static CGContextRef Canvas(size_t w, size_t h, double gray) CF_RETURNS_RETAINED {
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
  CGColorSpaceRelease(srgb);
  CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
  CGContextSetRGBFillColor(c, gray, gray, gray, 1);
  CGContextFillRect(c, CGRectMake(0, 0, w, h));
  return c;
}

// ---------------------------------------------------------------- comparing
NSString *PictureDifference(NSString *before, NSString *after, NSString *diff, BOOL exact) {
  NSDictionary *found = SRDifference(before, after, exact, nil);
  NSArray<NSDictionary *> *regions = found[@"regions"];
  if (found[@"error"] || !regions.count) {
    return found[@"error"];
  }
  CGImageRef marked = (__bridge CGImageRef)found[@"marked"], was = Read(before, 0), is = Read(after, 0);
  size_t w = CGImageGetWidth(marked), h = CGImageGetHeight(marked);
  CGRect side = CGRectMake(0, 0, w, h);
  size_t stride = w + kDiffGap;
  CGContextRef c = Canvas(2 * stride + w, h, 1);
  CGContextDrawImage(c, side, was);
  CGContextDrawImage(c, CGRectOffset(side, stride, 0), is);
  CGContextDrawImage(c, CGRectOffset(side, 2 * stride, 0), marked);
  Write(c, diff);
  CGContextRelease(c);
  CGImageRelease(was);
  CGImageRelease(is);
  NSMutableArray *places = [NSMutableArray array];
  for (NSDictionary *region in [regions subarrayWithRange:NSMakeRange(0, MIN(regions.count, 3))]) {
    [places addObject:SRPlace(region)];
  }
  NSString *more = regions.count > 3 ? [NSString stringWithFormat:@" and %lu more", regions.count - 3] : @"";
  return [NSString stringWithFormat:@"changed at %@%@", [places componentsJoinedByString:@", "], more];
}

// ---------------------------------------------------------------- sheets
enum { kMost = kSheetSide, kTall = 620, kGap = 20, kLabel = 26 };   // pixels

static void Label(CGContextRef c, NSString *text, CGRect in) {
  CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 15, NULL);
  NSDictionary *look = @{ (id)kCTFontAttributeName: (__bridge id)font };
  CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:look]);
  CTLineRef more = CTLineCreateWithAttributedString((CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"…" attributes:look]);
  CTLineRef fits = CTLineCreateTruncatedLine(line, in.size.width, kCTLineTruncationMiddle, more);
  CGContextSetTextPosition(c, in.origin.x, in.origin.y + 7);
  if (fits) {
    CTLineDraw(fits, c);
    CFRelease(fits);
  }
  CFRelease(more);
  CFRelease(line);
  CFRelease(font);
}

static CGImageRef ReadPart(NSString *path, NSValue *clip) CF_RETURNS_RETAINED {
  if (!clip) {
    return Read(path, kMost);
  }
  CGImageRef all = Read(path, 0), part = CGImageCreateWithImageInRect(all, clip.rectValue);
  CGImageRelease(all);
  return part;
}

NSArray<NSString *> *WriteSheets(NSArray<NSDictionary *> *pictures, NSUInteger columns, double height, NSString *path) {
  NSMutableArray<NSMutableArray *> *sheets = [NSMutableArray arrayWithObject:[NSMutableArray array]];   // of { image, label, x, y, w, h }
  double x = kGap, y = kGap, tallest = 0;
  NSUInteger column = 0;
  for (NSDictionary *p in pictures) {
    CGImageRef image = ReadPart(p[@"path"], p[@"clip"]);
    if (!image) {
      continue;
    }
    double tall = MIN(height ?: MIN(kTall, CGImageGetHeight(image)), kMost - 2 * kGap - kLabel);
    double scale = MIN(tall / CGImageGetHeight(image), (double)(kMost - 2 * kGap) / CGImageGetWidth(image));
    double w = MAX(round(CGImageGetWidth(image) * scale), 1), h = MAX(round(CGImageGetHeight(image) * scale), 1);
    if (column == columns || x + w + kGap > kMost) {
      x = kGap;
      y += tallest + kLabel + kGap;
      column = 0;
      tallest = 0;
    }
    if (y + kLabel + h + kGap > kMost) {
      [sheets addObject:[NSMutableArray array]];
      x = y = kGap;
      column = 0;
      tallest = 0;
    }
    [sheets.lastObject addObject:@{ @"image": CFBridgingRelease(image), @"label": p[@"label"], @"at": @[ @(x), @(y), @(w), @(h) ] }];
    x += w + kGap;
    column++;
    tallest = MAX(tallest, h);
  }
  NSMutableArray *paths = [NSMutableArray array];
  for (NSArray *cells in sheets) {
    double w = 0, h = 0;
    for (NSDictionary *cell in cells) {
      NSArray<NSNumber *> *at = cell[@"at"];
      w = MAX(w, at[0].doubleValue + at[2].doubleValue + kGap);
      h = MAX(h, at[1].doubleValue + kLabel + at[3].doubleValue + kGap);
    }
    if (!w) {
      continue;
    }
    CGContextRef c = Canvas((size_t)w, (size_t)h, 0.8);
    CGContextSetRGBFillColor(c, 0, 0, 0, 1);
    for (NSDictionary *cell in cells) {
      NSArray<NSNumber *> *at = cell[@"at"];
      double cx = at[0].doubleValue, top = h - at[1].doubleValue, cw = at[2].doubleValue, ch = at[3].doubleValue;
      Label(c, cell[@"label"], CGRectMake(cx, top - kLabel, cw, kLabel));
      CGImageRef image = (__bridge CGImageRef)cell[@"image"];
      CGContextSetInterpolationQuality(c, cw > CGImageGetWidth(image) ? kCGInterpolationNone : kCGInterpolationHigh);
      CGContextDrawImage(c, CGRectMake(cx, top - kLabel - ch, cw, ch), image);
    }
    NSString *file = [path stringByAppendingString:sheets.count > 1 ? [NSString stringWithFormat:@"-%lu.png", paths.count + 1] : @".png"];
    BOOL written = Write(c, file);
    CGContextRelease(c);
    if (!written) {
      return nil;
    }
    [paths addObject:file];
  }
  return paths;
}
