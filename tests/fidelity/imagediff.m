// imagediff — compares two screenshots of the same size and prints where they differ, in points, the largest region first.
//   imagediff [-s scale] [-t tolerance] [-g gap] [-i x,y,w,h]... [-o diff.png] <a.png> <b.png>
// A pixel differs if one of its channels does by more than the tolerance (0-255, default 4). Differing pixels less than
// a gap apart (points, default 8) are one region. -i leaves a rectangle out; -o writes b, dimmed, with the pixels that
// differ in red. Exits 0 if nothing differs, 1 if something does, 2 if the images can't be compared.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>

typedef struct {
  size_t w, h;
  uint8_t *px;   // RGBA, sRGB
} Image;

static Image Load(NSString *path) {
  Image image = {0};
  CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
  CGImageRef cg = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
  if (!cg) {
    fprintf(stderr, "imagediff: can't read %s\n", path.UTF8String);
    exit(2);
  }
  image.w = CGImageGetWidth(cg);
  image.h = CGImageGetHeight(cg);
  image.px = calloc(image.w * image.h, 4);
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(image.px, image.w, image.h, 8, image.w * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
  CGContextDrawImage(context, CGRectMake(0, 0, image.w, image.h), cg);
  CGContextRelease(context);
  CGColorSpaceRelease(srgb);
  CGImageRelease(cg);
  CFRelease(source);
  return image;
}

static int Difference(const uint8_t *a, const uint8_t *b) {
  int most = 0;
  for (int c = 0; c < 3; c++) {
    most = MAX(most, abs(a[c] - b[c]));
  }
  return most;
}

typedef struct {
  size_t x0, y0, x1, y1, pixels;
  int most;
} Region;

static Region *Merge(Region *tiles, size_t columns, size_t rows, size_t *count) {
  Region *regions = NULL;
  *count = 0;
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
          if (!t->pixels) {
            continue;
          }
          region = (Region){ MIN(region.x0, t->x0), MIN(region.y0, t->y0), MAX(region.x1, t->x1), MAX(region.y1, t->y1),
                             region.pixels + t->pixels, MAX(region.most, t->most) };
          t->pixels = 0;
          stack[depth++] = ny * columns + nx;
        }
      }
    }
    regions = realloc(regions, (*count + 1) * sizeof *regions);
    regions[(*count)++] = region;
  }
  free(stack);
  return regions;
}

static void Save(Image image, NSString *path) {
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(image.px, image.w, image.h, 8, image.w * 4, srgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
  CGImageRef cg = CGBitmapContextCreateImage(context);
  CGImageDestinationRef file = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
  if (file) {
    CGImageDestinationAddImage(file, cg, NULL);
  }
  if (!file || !CGImageDestinationFinalize(file)) {
    fprintf(stderr, "imagediff: can't write %s\n", path.UTF8String);
    exit(2);
  }
  CFRelease(file);
  CGImageRelease(cg);
  CGContextRelease(context);
  CGColorSpaceRelease(srgb);
}

static void Usage(void) {
  fprintf(stderr, "usage: imagediff [-s scale] [-t tolerance] [-g gap] [-i x,y,w,h]... [-o diff.png] <a.png> <b.png>\n");
  exit(2);
}

int main(int argc, char **argv) {
  @autoreleasepool {
    double scale = 3, gap = 8;
    int tolerance = 4, option;
    NSString *output;
    NSMutableArray<NSValue *> *ignored = [NSMutableArray array];
    while ((option = getopt(argc, argv, "s:t:g:i:o:")) != -1) {
      CGRect r;
      switch (option) {
        case 's': scale = atof(optarg); break;
        case 't': tolerance = atoi(optarg); break;
        case 'g': gap = atof(optarg); break;
        case 'o': output = @(optarg); break;
        case 'i':
          if (sscanf(optarg, "%lf,%lf,%lf,%lf", &r.origin.x, &r.origin.y, &r.size.width, &r.size.height) != 4) {
            Usage();
          }
          [ignored addObject:[NSValue valueWithRect:NSRectFromCGRect(r)]];
          break;
        default: Usage();
      }
    }
    if (argc - optind != 2 || scale <= 0 || gap <= 0) {
      Usage();
    }
    Image a = Load(@(argv[optind])), b = Load(@(argv[optind + 1]));
    if (a.w != b.w || a.h != b.h) {
      printf("sizes differ: %zux%zu and %zux%zu\n", a.w, a.h, b.w, b.h);
      return 2;
    }
    size_t tile = MAX(1, (size_t)(gap * scale)), columns = (a.w + tile - 1) / tile, rows = (a.h + tile - 1) / tile, total = 0;
    Region *tiles = calloc(columns * rows, sizeof *tiles);
    for (size_t y = 0; y < a.h; y++) {
      for (size_t x = 0; x < a.w; x++) {
        uint8_t *q = b.px + (y * b.w + x) * 4;
        int difference = Difference(a.px + (y * a.w + x) * 4, q);
        for (NSValue *v in difference > tolerance ? ignored : nil) {
          if (NSPointInRect(NSMakePoint(x / scale, y / scale), v.rectValue)) {
            difference = 0;
          }
        }
        if (difference > tolerance) {
          Region *t = &tiles[y / tile * columns + x / tile];
          *t = t->pixels ? (Region){ MIN(t->x0, x), t->y0, MAX(t->x1, x + 1), y + 1, t->pixels + 1, MAX(t->most, difference) }
                         : (Region){ x, y, x + 1, y + 1, 1, difference };
          total++;
        }
        for (int c = 0; c < 3; c++) {
          q[c] = difference > tolerance ? (c ? 0 : 255) : 191 + q[c] / 4;
        }
      }
    }
    if (output) {
      Save(b, output);
    }
    size_t count;
    Region *regions = Merge(tiles, columns, rows, &count);
    qsort_b(regions, count, sizeof *regions, ^int(const void *l, const void *r) {
      size_t lp = ((const Region *)l)->pixels, rp = ((const Region *)r)->pixels;
      return lp < rp ? 1 : lp > rp ? -1 : 0;
    });
    printf("%.3f %% of the pixels differ, in %zu region%s\n", 100.0 * total / (a.w * a.h), count, count == 1 ? "" : "s");
    for (size_t i = 0; i < count; i++) {
      Region r = regions[i];
      printf("  x %.1f  y %.1f  %.1f x %.1f pt  %zu px, by up to %d\n", r.x0 / scale, r.y0 / scale, (r.x1 - r.x0) / scale,
             (r.y1 - r.y0) / scale, r.pixels, r.most);
    }
    return total ? 1 : 0;
  }
}
