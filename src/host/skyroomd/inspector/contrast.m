// contrast.m — see contrast.h. What the layer drew is a mask: where it is opaque the picture has the color of the letters, where it is clear
// that of what is behind them. So effects, glass and the opacity of everything around are in the colors, and nothing is taken from the
// app's word for it.
#import "contrast.h"

NSData *SRPixelsOf(CGImageRef image) {
  size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
  NSMutableData *pixels = [NSMutableData dataWithLength:width * height * sizeof(SRPixel)];
  CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * sizeof(SRPixel), srgb, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
  CGContextDrawImage(context, CGRectMake(0, 0, width, height), image);
  CGContextRelease(context);
  CGColorSpaceRelease(srgb);
  return pixels;
}

void SREachShape(NSData *pixels, size_t width, uint8_t least, void (^shape)(const size_t *at, size_t count)) {
  const SRPixel *all = pixels.bytes;
  size_t count = pixels.length / sizeof(SRPixel);
  NSMutableData *seen = [NSMutableData dataWithLength:count], *found = [NSMutableData dataWithLength:count * sizeof(size_t)];
  uint8_t *done = seen.mutableBytes;
  size_t *at = found.mutableBytes;
  for (size_t start = 0; start < count; start++) {
    if (done[start] || all[start].a < least) {
      continue;
    }
    size_t size = 1;
    at[0] = start;
    done[start] = 1;
    for (size_t k = 0; k < size; k++) {
      size_t i = at[k], x = i % width;
      const size_t next[] = { x ? i - 1 : i, x + 1 < width ? i + 1 : i, i >= width ? i - width : i, i + width < count ? i + width : i };
      for (int n = 0; n < 4; n++) {
        if (!done[next[n]] && all[next[n]].a >= least) {
          done[next[n]] = 1;
          at[size++] = next[n];
        }
      }
    }
    shape(at, size);
  }
}

// Whether a part is clearly less opaque than the letters: a word in a secondary color, or a clear color behind them. Each letter is looked at
// as a whole, since the edges of all are less opaque, and an area counts where the pixels all around have the same opacity.
static BOOL HasSeveralOpacities(NSData *mask, size_t width, size_t height, uint8_t full) {
  const SRPixel *pixels = mask.bytes;
  __block size_t all = 0, weak = 0, area = 0;
  SREachShape(mask, width, 1, ^(const size_t *at, size_t count) {
    uint8_t most = 0;
    for (size_t n = 0; n < count; n++) {
      size_t i = at[n], x = i % width;
      most = MAX(most, pixels[i].a);
      BOOL same = pixels[i].a < full * 0.85 && x && x + 1 < width && i >= width && i + width < width * height;
      for (int k = 0; k < 9 && same; k++) {
        same = pixels[i + (k / 3) * width - width + k % 3 - 1].a == pixels[i].a;
      }
      area += same;
    }
    all += count;
    weak += most < full * 0.85 ? count : 0;
  });
  return MAX(weak, area) > all * 0.1;
}

// The color most of them have, give or take what nobody sees; NO: not as large a part of them has one.
static BOOL Common(NSData *pixels, double part, SRPixel *common) {
  NSMutableData *sorted = [pixels mutableCopy];
  const SRPixel *all = sorted.bytes;
  NSUInteger count = pixels.length / sizeof(SRPixel), same = 0, longest = 0;
  qsort_b(sorted.mutableBytes, count, sizeof(SRPixel), ^int(const void *a, const void *b) {
    return memcmp(a, b, sizeof(SRPixel));
  });
  for (NSUInteger i = 0, from = 0; i < count; i++) {
    from = memcmp(&all[i], &all[from], sizeof(SRPixel)) ? i : from;
    if (i - from + 1 > longest) {
      longest = i - from + 1;
      *common = all[i];
    }
  }
  for (NSUInteger i = 0; i < count; i++) {
    same += abs(all[i].r - common->r) < 8 && abs(all[i].g - common->g) < 8 && abs(all[i].b - common->b) < 8;
  }
  return same >= count * part;
}

static double Luminance(SRPixel p) {   // WCAG 2
  double sum = 0;
  const double channels[] = { p.r, p.g, p.b }, weights[] = { 0.2126, 0.7152, 0.0722 };
  for (int i = 0; i < 3; i++) {
    double c = channels[i] / 255;
    sum += weights[i] * (c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4));
  }
  return sum;
}

NSDictionary *SRContrastOf(SRLayerMirror *mirror, NSNumber *nid, NSData *screen, size_t across, NSString *why) {
  SRMirrorNode *node = mirror.nodes[nid];
  CGImageRef drawn = [mirror imageNamed:node.props[@"contentsImage"]];
  if (!drawn || !screen) {
    return drawn ? @{ @"unknown": why ?: @"there is no picture of the screen" } : nil;
  }
  CALayer *layer = node.layer, *root = mirror.rootLayer;
  CGRect b = layer.bounds;
  size_t width = CGImageGetWidth(drawn), height = CGImageGetHeight(drawn), down = screen.length / sizeof(SRPixel) / MAX(across, 1);
  NSData *mask = SRPixelsOf(drawn);
  const SRPixel *letters = mask.bytes, *seen = screen.bytes;
  uint8_t full = 0;
  for (size_t i = 0; i < width * height; i++) {
    full = MAX(full, letters[i].a);
  }
  BOOL flipped = layer.contentsAreFlipped;
  CGPoint (^place)(double, double) = ^(double x, double y) {   // on the screen, of a point of the image from its upper left corner, both 0 to 1
    CGPoint moved = CGPointApplyAffineTransform(CGPointMake(x * b.size.width, (flipped ? y : 1 - y) * b.size.height), layer.contentsTransform);
    return [layer convertPoint:CGPointMake(b.origin.x + moved.x, b.origin.y + moved.y) toLayer:root];
  };
  CGPoint origin = place(0, 0), right = place(1, 0), below = place(0, 1);
  double scale = across / root.bounds.size.width;
  NSMutableData *own = [NSMutableData data], *on = [NSMutableData data], *behind = [NSMutableData data];
  for (size_t y = 0; y < height; y++) {
    for (size_t x = 0; x < width; x++) {
      uint8_t alpha = letters[y * width + x].a;
      if (alpha && alpha < full) {
        continue;
      }
      double u = (x + 0.5) / width, v = (y + 0.5) / height;
      CGPoint p = { (origin.x + u * (right.x - origin.x) + v * (below.x - origin.x)) * scale, (origin.y + u * (right.y - origin.y) + v * (below.y - origin.y)) * scale };
      if (p.x >= 0 && p.y >= 0 && p.x < across && p.y < down) {
        [alpha ? own : nil appendBytes:&letters[y * width + x] length:sizeof(SRPixel)];
        [alpha ? on : behind appendBytes:&seen[(size_t)p.y * across + (size_t)p.x] length:sizeof(SRPixel)];
      }
    }
  }
  if (!full || !behind.length) {   // a picture, or nothing
    return nil;
  }
  if (on.length < 6 * sizeof(SRPixel)) {
    return @{ @"unknown": @"its lines are too thin for a pixel to have their color" };
  }
  BOOL fits = fabs(width / layer.contentsScale - b.size.width) < 1 && fabs(height / layer.contentsScale - b.size.height) < 1;
  if (node.props[@"contentsRect"] || node.props[@"contentsCenter"] || (node.props[@"contentsGravity"] && !fits)) {
    return @{ @"unknown": @"its image is cropped or doesn't fill the layer" };
  }
  SRPixel color = {0}, background = {0};
  if (!Common(own, 0.99, &color) || HasSeveralOpacities(mask, width, height, full)) {
    return @{ @"unknown": @"it has several colors or opacities" };
  }
  if (!Common(behind, 0.7, &background)) {
    return @{ @"unknown": @"what is behind it has several colors, or something covers it" };
  }
  if (!Common(on, 0.9, &color)) {
    return @{ @"unknown": @"it is seen in several colors, or something covers it" };
  }
  double a = Luminance(color), c = Luminance(background), ratio = (MAX(a, c) + 0.05) / (MIN(a, c) + 0.05);
  if (ratio < 1.05) {
    return @{ @"unknown": @"it isn't seen: something covers it, or it has the color of what is behind it" };
  }
  NSString *(^hex)(SRPixel) = ^(SRPixel p) {
    return [NSString stringWithFormat:@"#%02X%02X%02X", p.r, p.g, p.b];
  };
  return @{ @"color": hex(color), @"background": hex(background), @"contrast": @(floor(ratio * 10) / 10) };
}

NSString *SRSaidOfContrast(NSDictionary *contrast) {
  return !contrast ? @"" : contrast[@"unknown"] ? [NSString stringWithFormat:@" contrast=unknown (%@)", contrast[@"unknown"]]
                                                : [NSString stringWithFormat:@" seen=%@ on %@ contrast=%g", contrast[@"color"], contrast[@"background"], [contrast[@"contrast"] doubleValue]];
}
