// pictures.m — see pictures.h.
#import "pictures.h"
#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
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
  CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
  if (!to) {
    CGImageRelease(image);
    return NO;
  }
  CGImageDestinationAddImage(to, image, NULL);
  BOOL written = CGImageDestinationFinalize(to);
  CFRelease(to);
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
// Of 255. The scaler draws a photo a little differently each time, which scatters single pixels of up to 12 % over it.
enum { kClear = 41, kSlight = 13, kLine = 40, kBlock = 5 };

NSString *PictureDifference(NSString *before, NSString *after, double scale, NSString *diff) {
  CGImageRef a = Read(before, 0), b = Read(after, 0);
  size_t w = b ? (size_t)round(CGImageGetWidth(b) / scale) : 0, h = b ? (size_t)round(CGImageGetHeight(b) / scale) : 0;
  NSString *problem = !a || !b ? @"the picture can't be read" : nil;
  if (!problem && (CGImageGetWidth(a) != CGImageGetWidth(b) || CGImageGetHeight(a) != CGImageGetHeight(b))) {
    problem = [NSString stringWithFormat:@"another size: %zux%zu pixels, was %zux%zu", CGImageGetWidth(b), CGImageGetHeight(b), CGImageGetWidth(a), CGImageGetHeight(a)];
  }
  if (problem) {
    CGImageRelease(a);
    CGImageRelease(b);
    return problem;
  }
  CGRect all = CGRectMake(0, 0, w, h);
  CGContextRef ca = Canvas(w, h, 0), cb = Canvas(w, h, 0);
  CGContextDrawImage(ca, all, a);
  CGContextDrawImage(cb, all, b);
  const uint8_t *pa = CGBitmapContextGetData(ca), *pb = CGBitmapContextGetData(cb);
  uint8_t *slight = calloc(w * h, 1);
  int *block = calloc(w * h, sizeof *block), *down = calloc(w, sizeof *down);   // the largest square, and column, that ends here
  size_t x0 = w, y0 = h, x1 = 0, y1 = 0;
  for (size_t y = 0; y < h; y++) {
    int across = 0;
    for (size_t x = 0; x < w; x++) {
      size_t i = y * w + x;
      int most = 0;
      for (int c = 0; c < 3; c++) {
        most = MAX(most, abs(pa[i * 4 + c] - pb[i * 4 + c]));
      }
      if (most < kSlight) {
        across = down[x] = 0;
        continue;
      }
      slight[i] = 1;
      across++;
      down[x]++;
      block[i] = 1 + (x && y ? MIN(block[i - 1], MIN(block[i - w], block[i - w - 1])) : 0);
      BOOL wide = across >= kLine, high = down[x] >= kLine, thick = block[i] >= kBlock;
      if (most < kClear && !wide && !high && !thick) {
        continue;
      }
      x0 = MIN(x0, x + 1 - (size_t)(wide ? across : thick ? block[i] : 1));
      y0 = MIN(y0, y + 1 - (size_t)(high ? down[x] : thick ? block[i] : 1));
      x1 = MAX(x1, x + 1);
      y1 = MAX(y1, y + 1);
    }
  }
  NSString *where = nil;
  if (x1) {
    where = [NSString stringWithFormat:@"in %zux%zu points at %zu,%zu", x1 - x0, y1 - y0, x0, y0];
    CGContextRef c = Canvas(w * 3 + 40, h, 1);
    CGContextDrawImage(c, all, a);
    CGContextDrawImage(c, CGRectOffset(all, w + 20, 0), b);
    CGRect last = CGRectOffset(all, 2 * w + 40, 0);
    CGContextDrawImage(c, last, b);
    CGContextSetRGBFillColor(c, 1, 1, 1, 0.7);
    CGContextFillRect(c, last);
    CGContextSetRGBFillColor(c, 1, 0, 0, 1);
    for (size_t i = 0; i < w * h; i++) {
      if (slight[i]) {
        CGContextFillRect(c, CGRectMake(last.origin.x + i % w, h - 1 - i / w, 1, 1));
      }
    }
    Write(c, diff);
    CGContextRelease(c);
  }
  free(slight);
  free(block);
  free(down);
  CGContextRelease(ca);
  CGContextRelease(cb);
  CGImageRelease(a);
  CGImageRelease(b);
  return where;
}

// ---------------------------------------------------------------- sheets
enum { kMost = 2000, kTall = 620, kGap = 20, kLabel = 26 };   // pixels: what a model sees without scaling it down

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

NSArray<NSString *> *WriteSheets(NSArray<NSDictionary *> *pictures, NSUInteger columns, NSString *path) {
  NSMutableArray<NSMutableArray *> *sheets = [NSMutableArray arrayWithObject:[NSMutableArray array]];   // of { image, label, x, y, w, h }
  double x = kGap, y = kGap, tallest = 0;
  NSUInteger column = 0;
  for (NSDictionary *p in pictures) {
    CGImageRef image = Read(p[@"path"], kMost);
    if (!image) {
      continue;
    }
    double shrink = MIN((double)kTall / CGImageGetHeight(image), (double)(kMost - 2 * kGap) / CGImageGetWidth(image));
    double w = round(CGImageGetWidth(image) * shrink), h = round(CGImageGetHeight(image) * shrink);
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
      CGContextDrawImage(c, CGRectMake(cx, top - kLabel - ch, cw, ch), (__bridge CGImageRef)cell[@"image"]);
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
