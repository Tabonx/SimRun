// diff.m — `skyroom diff`: whether two screenshots show the same, and where they don't (docs/reference.md).
#import "diff.h"
#import "client.h"
#import "png/png.h"
#import <ImageIO/ImageIO.h>

typedef struct {
  size_t width, height;
  double scale;      // pixels per point
  uint8_t *pixels;   // RGBX, sRGB; one a point once shrunk
  BOOL windows;      // of a macOS app, all of which count
} Picture;

typedef struct {
  size_t x0, y0, x1, y1, pixels;
  int most;      // of 255
  BOOL counts;   // is more than noise
} Region;

// What a file doesn't say, its size does: a phone's screen is at 3x, or 2x if small, an iPad's at 2x.
static double Scale(double dpi, size_t width, size_t height) {
  size_t side = MIN(width, height);
  return dpi > 72 ? round(dpi / 72 * 100) / 100 : side >= 1125 && side <= 1320 ? 3 : side >= 640 ? 2 : 1;
}

static BOOL Load(NSString *path, Picture *p) {
  NSData *file = [NSData dataWithContentsOfFile:path] ?: NSData.data;
  p->pixels = SRPNGPixels(file, &p->width, &p->height, &p->scale, &p->windows);
  if (p->pixels) {
    p->scale = round(p->scale * 100) / 100;
    return YES;
  }
  CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)file, NULL);
  CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
  if (image) {
    NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    p->width = CGImageGetWidth(image);
    p->height = CGImageGetHeight(image);
    p->scale = Scale([about[(id)kCGImagePropertyDPIWidth] doubleValue], p->width, p->height);
    p->pixels = calloc(p->width * p->height, 4);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(p->pixels, p->width, p->height, 8, p->width * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGContextDrawImage(context, CGRectMake(0, 0, p->width, p->height), image);
    CGContextRelease(context);
    CGColorSpaceRelease(srgb);
    CGImageRelease(image);
  }
  if (source) {
    CFRelease(source);
  }
  return p->pixels != NULL;
}

// One pixel a point: what the scaler and antialiasing move about cancels out.
static void Shrink(Picture *p) {
  size_t n = MAX((size_t)lround(p->scale), 1);
  uint8_t *small = SRShrunk(p->pixels, p->width, p->height, p->width * 4, n);
  free(p->pixels);
  *p = (Picture){ p->width / n, p->height / n, 1, small, p->windows };
}

static int Difference(Picture a, Picture b, size_t i) {
  int most = 0;
  for (int c = 0; c < 3; c++) {
    most = MAX(most, abs(a.pixels[i * 4 + c] - b.pixels[i * 4 + c]));
  }
  return most;
}

// Differences that touch, or nearly: `tiles` next to each other.
static NSData *Regions(Region *tiles, size_t columns, size_t rows) {
  NSMutableData *regions = [NSMutableData data];
  size_t *stack = malloc(columns * rows * sizeof *stack);
  for (size_t start = 0; start < columns * rows; start++) {
    if (!tiles[start].pixels) {
      continue;
    }
    Region region = tiles[start];
    size_t depth = 0;
    tiles[start].pixels = 0;
    stack[depth++] = start;
    while (depth) {
      size_t at = stack[--depth], x = at % columns, y = at / columns;
      for (size_t ny = y ? y - 1 : 0; ny <= MIN(y + 1, rows - 1); ny++) {
        for (size_t nx = x ? x - 1 : 0; nx <= MIN(x + 1, columns - 1); nx++) {
          Region *t = &tiles[ny * columns + nx];
          if (t->pixels) {
            region = (Region){ MIN(region.x0, t->x0), MIN(region.y0, t->y0), MAX(region.x1, t->x1), MAX(region.y1, t->y1),
                               region.pixels + t->pixels, MAX(region.most, t->most), region.counts || t->counts };
            t->pixels = 0;
            stack[depth++] = ny * columns + nx;
          }
        }
      }
    }
    [regions appendBytes:&region length:sizeof region];
  }
  free(stack);
  qsort_b(regions.mutableBytes, regions.length / sizeof(Region), sizeof(Region), ^int(const void *l, const void *r) {
    size_t lp = ((const Region *)l)->pixels, rp = ((const Region *)r)->pixels;
    return lp < rp ? 1 : lp > rp ? -1 : 0;
  });
  return regions;
}

// Whether column x is of one color from y0 to y1.
static BOOL IsPlain(Picture p, size_t x, size_t y0, size_t y1) {
  const uint8_t *first = p.pixels + (y0 * p.width + x) * 4;
  for (size_t y = y0; y < y1; y++) {
    for (int c = 0; c < 3; c++) {
      if (abs(p.pixels[(y * p.width + x) * 4 + c] - first[c]) > 13) {
        return NO;
      }
    }
  }
  return YES;
}
// A blinking caret: a thin bar whose middle is plain in both pictures. Its ends are round, its sides may touch a letter.
static BOOL IsCaret(Region r, Picture a, Picture b) {
  if (r.x1 - r.x0 < 2 || r.x1 - r.x0 > 4 || r.y1 - r.y0 < 16 || r.y1 - r.y0 > 60) {
    return NO;
  }
  for (size_t x = r.x0; x < r.x1; x++) {
    if (IsPlain(a, x, r.y0 + 2, r.y1 - 2) && IsPlain(b, x, r.y0 + 2, r.y1 - 2)) {
      return YES;
    }
  }
  return NO;
}

static CGImageRef Image(Picture p) CF_RETURNS_RETAINED {
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(p.pixels, p.width, p.height, 8, p.width * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
  CGImageRef image = CGBitmapContextCreateImage(context);
  CGContextRelease(context);
  CGColorSpaceRelease(srgb);
  return image;
}

NS_FORMAT_FUNCTION(2, 3)
static NSDictionary *Wrong(Picture pictures[2], NSString *format, ...) {
  va_list ap;
  va_start(ap, format);
  NSString *error = [[NSString alloc] initWithFormat:format arguments:ap];
  va_end(ap);
  free(pictures[0].pixels);
  free(pictures[1].pixels);
  return @{ @"error": error };
}

NSDictionary *SRDifference(NSString *before, NSString *after, BOOL exact, NSArray<NSString *> *ignore) {
  Picture loaded[2] = {}, *pictures = loaded;
  double sizes[2][3], (*points)[3] = sizes;
  dispatch_apply(2, DISPATCH_APPLY_AUTO, ^(size_t i) {
    if (!Load((i ? after : before), &pictures[i])) {
      return;
    }
    points[i][0] = round(pictures[i].width / pictures[i].scale);
    points[i][1] = round(pictures[i].height / pictures[i].scale);
    points[i][2] = pictures[i].scale;
    if (!exact) {
      Shrink(&pictures[i]);
    }
  });
  for (int i = 0; i < 2; i++) {
    if (!loaded[i].pixels) {
      return Wrong(loaded, @"can't read %@", (i ? after : before));
    }
  }
  Picture a = loaded[0], b = loaded[1];
  if (a.width != b.width || a.height != b.height) {
    return Wrong(loaded, @"pictures of different screens: %.0fx%.0f at %gx and %.0fx%.0f at %gx", sizes[0][0], sizes[0][1], sizes[0][2],
                          sizes[1][0], sizes[1][1], sizes[1][2]);
  }
  double scale = exact ? sizes[1][2] : 1;

  uint8_t *left = calloc(a.width * a.height, 1);   // the pixels to leave out
  void (^leave)(double, double, double, double) = ^(double x, double y, double w, double h) {
    for (size_t py = MAX(floor(y * scale), 0); py < MIN(ceil((y + h) * scale), a.height); py++) {
      for (size_t px = MAX(floor(x * scale), 0); px < MIN(ceil((x + w) * scale), a.width); px++) {
        left[py * a.width + px] = 1;
      }
    }
  };
  for (NSString *rect in ignore) {
    CGRect r;
    if (!SRReadArea(rect, &r)) {
      return Wrong(loaded, @"--ignore takes x,y,width,height in points");
    }
    leave(r.origin.x, r.origin.y, r.size.width, r.size.height);
  }
  if (!exact && !a.windows && !b.windows) {
    size_t shorter = MIN(a.width, a.height), longer = MAX(a.width, a.height);
    BOOL cover = shorter == 466 && longer == 678, folds = cover || (shorter == 669 && longer == 951), tall = a.height > a.width;
    BOOL phone = shorter < 600, homeButton = phone && longer < 700 && !folds;
    if (folds) {   // an iPhone Duo has the status bar in the corner
      double width = tall && !cover ? 144 : 84;
      leave(a.width - width, 0, width, cover ? (tall ? 174 : 0) : tall ? 82 : 124);
    }
    leave(0, 0, a.width, folds ? 0 : !phone ? 32 : a.width > a.height ? 0 : homeButton ? 20 : 62);   // the status bar and the home indicator
    leave(0, a.height - 16.0, a.width, homeButton ? 0 : 16);
  }

  // Noise is faint and thin. What counts is a clear difference, or a faint one in a line or a block.
  int faint = exact ? 4 : 12, clear = exact ? 4 : 40;
  size_t tile = lround(4 * scale), columns = (a.width + tile - 1) / tile, rows = (a.height + tile - 1) / tile;
  Region *tiles = calloc(columns * rows, sizeof *tiles);
  unsigned *down = calloc(a.width, sizeof *down);
  for (size_t y = 0; y < a.height; y++) {
    unsigned run = 0, thick = 0;
    for (size_t x = 0; x < a.width; x++) {
      size_t i = y * a.width + x;
      int difference = left[i] ? 0 : Difference(a, b, i);
      BOOL differs = difference > faint;
      run = differs ? run + 1 : 0;
      down[x] = differs ? down[x] + 1 : 0;
      thick = down[x] >= 5 ? thick + 1 : 0;
      if (differs) {
        Region *t = &tiles[y / tile * columns + x / tile];
        *t = t->pixels ? (Region){ MIN(t->x0, x), t->y0, MAX(t->x1, x + 1), y + 1, t->pixels + 1, MAX(t->most, difference), t->counts }
                       : (Region){ x, y, x + 1, y + 1, 1, difference, NO };
        t->counts |= difference > clear || run >= 40 || down[x] >= 40 || thick >= 5;
      }
    }
  }
  NSData *found = Regions(tiles, columns, rows);
  NSMutableArray *changes = [NSMutableArray array], *carets = [NSMutableArray array];
  const Region *regions = found.bytes;
  for (size_t i = 0; i < found.length / sizeof *regions; i++) {
    Region r = regions[i];
    if (r.counts) {
      NSDictionary *place = @{ @"x": @(r.x0 / scale), @"y": @(r.y0 / scale), @"width": @((r.x1 - r.x0) / scale), @"height": @((r.y1 - r.y0) / scale),
                               @"pixels": @(r.pixels), @"most": @(r.most) };
      [!exact && IsCaret(r, a, b) ? carets : changes addObject:place];
    }
  }

  for (size_t i = 0; i < b.width * b.height; i++) {
    BOOL differs = !left[i] && Difference(a, b, i) > faint;
    for (int c = 0; c < 3; c++) {
      b.pixels[i * 4 + c] = differs ? (c ? 0 : 255) : 191 + b.pixels[i * 4 + c] / 4;
    }
  }
  id marked = CFBridgingRelease(Image(b));
  free(left);
  free(tiles);
  free(down);
  free(a.pixels);
  free(b.pixels);
  return @{ @"regions": changes, @"carets": carets, @"marked": marked };
}

BOOL SRWriteImage(CGImageRef image, NSString *path) {
  CGImageDestinationRef file = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
  if (!file) {
    return NO;
  }
  CGImageDestinationAddImage(file, image, NULL);
  BOOL written = CGImageDestinationFinalize(file);
  CFRelease(file);
  return written;
}

BOOL SRReadArea(NSString *text, CGRect *area) {
  double x, y, w, h;
  if (sscanf(text.UTF8String, "%lf,%lf,%lf,%lf", &x, &y, &w, &h) != 4) {
    return NO;
  }
  *area = CGRectMake(x, y, w, h);
  return YES;
}

static double Round(NSNumber *n) {
  return round(n.doubleValue * 10) / 10;
}
NSString *SRPlace(NSDictionary *region) {
  return [NSString stringWithFormat:@"%g,%g %gx%g", Round(region[@"x"]), Round(region[@"y"]), Round(region[@"width"]), Round(region[@"height"])];
}

static int Diff(NSMutableDictionary *o, NSMutableArray<NSString *> *files) {
  NSDictionary *found = SRDifference(files[0], files[1], [o[@"exact"] boolValue], o[@"ignore"]);
  if (found[@"error"]) {
    return FailWith(Error(@"usage", @"%@", found[@"error"]), nil);
  }
  if (o[@"output"] && !SRWriteImage((__bridge CGImageRef)found[@"marked"], o[@"output"])) {
    return FailWith(Error(@"usage", @"cannot write %@", o[@"output"]), nil);
  }
  NSArray<NSDictionary *> *changes = found[@"regions"], *carets = found[@"carets"];
  if (gJSON) {
    PrintJSON(@{ @"changed": @(changes.count > 0), @"regions": changes, @"carets": carets });
    return changes.count ? kFailed : kOK;
  }
  Print(changes.count ? [NSString stringWithFormat:@"changed in %lu place%s (x,y width x height):", changes.count, changes.count == 1 ? "" : "s"] : @"same");
  for (NSDictionary *r in [changes subarrayWithRange:NSMakeRange(0, MIN(changes.count, 20))]) {
    Print([NSString stringWithFormat:@"  %@, by up to %d %%", SRPlace(r), (int)lround([r[@"most"] intValue] / 2.55)]);
  }
  for (NSDictionary *r in carets) {
    Print([NSString stringWithFormat:@"left out a caret: %@", SRPlace(r)]);
  }
  return changes.count ? kFailed : kOK;
}
const Command DiffCommand = {
  .name = @"diff",
  .does = @"whether two screenshots show the same, and where not",
  .synopsis = @"[options] <a.png> <b.png>",
  .help = @"Whether two screenshots show the same, and where (in points) not; exits 1 if they don't. Leaves out the status bar, the home indicator, a caret and faint noise.",
  .options = OPTIONS({ @"--exact", nil, @"exact", @"leave out only what --ignore says" },
                     { @"--ignore", @"<x,y,width,height>", @"ignore", @"leave this out (repeatable)", kRepeated },
                     { @"-o, --output", @"<file.png>", @"output", @"the second one with the changes in red" }),
  .least = 2,
  .most = 2,
  .run = Diff,
};
