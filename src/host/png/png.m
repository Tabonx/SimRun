// png.m — see png.h.
#import "png.h"
#include <arm_neon.h>
#include <zlib.h>

enum { kNone = 0, kUp = 2 };   // PNG's filters: a row as it is, or less the one above it
enum { kStrips = 8 };

typedef struct __attribute__((packed)) {
  uint32_t width, height;
  uint8_t depth, color, compression, filter, interlace;
} Header;
typedef struct __attribute__((packed)) {
  uint32_t x, y;   // pixels per metre
  uint8_t metres;
} Density;
#define kStripsChunk "stRP"   // ours: each IDAT is a strip that can be read without the others. Editors have to drop it
static const Header kKind = { .depth = 8, .color = 2 };

static size_t strip_start(size_t height, size_t i) {
  return height * i / kStrips;
}

static void filter_row(uint8_t *out, const uint8_t *row, const uint8_t *above, size_t width) {
  size_t x = 0;
  for (; x + 16 <= width; x += 16) {
    uint8x16x4_t p = vld4q_u8(row + x * 4), q = vld4q_u8(above + x * 4);
    vst3q_u8(out + x * 3, ((uint8x16x3_t){ { vsubq_u8(p.val[2], q.val[2]), vsubq_u8(p.val[1], q.val[1]), vsubq_u8(p.val[0], q.val[0]) } }));
  }
  for (; x < width; x++) {
    for (int c = 0; c < 3; c++) {
      out[x * 3 + c] = row[x * 4 + 2 - c] - above[x * 4 + 2 - c];
    }
  }
}
static void append_chunk(NSMutableData *png, const char *type, NSData *data) {
  uint32_t size = htonl(data.length);
  [png appendBytes:&size length:4];
  size_t start = png.length;
  [png appendBytes:type length:4];
  [png appendData:data];
  uint32_t crc = htonl((uint32_t)crc32_z(0, (const Bytef *)png.bytes + start, png.length - start));
  [png appendBytes:&crc length:4];
}

NSData *SRPNG(const uint8_t *bgra, size_t width, size_t height, size_t rowBytes, double scale) {
  size_t line = 1 + width * 3;
  uint8_t *blank = calloc(width, 4);
  NSMutableArray<NSMutableData *> *strips = [NSMutableArray array];
  for (size_t i = 0; i < kStrips; i++) {
    [strips addObject:[NSMutableData dataWithBytes:"\x78\x01" length:i ? 0 : 2]];
  }
  uLong sums[kStrips], *sumOf = sums;
  dispatch_apply(kStrips, DISPATCH_APPLY_AUTO, ^(size_t i) {
    size_t from = strip_start(height, i), to = strip_start(height, i + 1), length = (to - from) * line;
    uint8_t *raw = malloc(length + 1);
    for (size_t y = from; y < to; y++) {
      uint8_t *out = raw + (y - from) * line;
      const uint8_t *row = bgra + y * rowBytes;
      *out = y == from ? kNone : kUp;
      filter_row(out + 1, row, y == from ? blank : row - rowBytes, width);
    }
    z_stream z = {};
    deflateInit2(&z, 1, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY);
    size_t room = deflateBound(&z, length) + 16, start = strips[i].length;   // room for the flush too
    strips[i].length += room;
    z.next_in = raw;
    z.avail_in = (uInt)length;
    z.next_out = (Bytef *)strips[i].mutableBytes + start;
    z.avail_out = (uInt)room;
    deflate(&z, i == kStrips - 1 ? Z_FINISH : Z_SYNC_FLUSH);   // a flushed stream goes on in the next strip's
    strips[i].length = start + z.total_out;
    deflateEnd(&z);
    sumOf[i] = adler32_z(1, raw, length);
    free(raw);
  });
  free(blank);
  uLong sum = 1;
  for (size_t i = 0; i < kStrips; i++) {
    sum = adler32_combine(sum, sums[i], (strip_start(height, i + 1) - strip_start(height, i)) * line);
  }
  [strips[kStrips - 1] appendBytes:&(uint32_t){ htonl((uint32_t)sum) } length:4];

  Header header = kKind;
  header.width = htonl(width);
  header.height = htonl(height);
  uint32_t dots = htonl((uint32_t)lround(scale * 72 / 0.0254));
  Density density = { dots, dots, 1 };
  NSMutableData *png = [NSMutableData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
  append_chunk(png, "IHDR", [NSData dataWithBytes:&header length:sizeof header]);
  append_chunk(png, "sRGB", [NSData dataWithBytes:"\0" length:1]);
  append_chunk(png, "pHYs", [NSData dataWithBytes:&density length:sizeof density]);
  append_chunk(png, kStripsChunk, NSData.data);
  for (NSData *strip in strips) {
    append_chunk(png, "IDAT", strip);
  }
  append_chunk(png, "IEND", NSData.data);
  return png;
}

uint8_t *SRShrunk(const uint8_t *pixels, size_t width, size_t height, size_t rowBytes, size_t n) {
  size_t w = width / n, h = height / n, across = w * n * 4;
  uint8_t *small = calloc(w * h, 4);
  uint16_t *sums = calloc(across, sizeof *sums);
  for (size_t y = 0; y < h; y++) {
    memset(sums, 0, across * sizeof *sums);
    for (size_t i = 0; i < n; i++) {
      const uint8_t *row = pixels + (y * n + i) * rowBytes;
      for (size_t x = 0; x < across; x++) {
        sums[x] += row[x];
      }
    }
    for (size_t x = 0; x < w * 4; x++) {
      unsigned sum = 0;
      for (size_t i = 0; i < n; i++) {
        sum += sums[(x / 4 * n + i) * 4 + x % 4];
      }
      small[y * w * 4 + x] = (sum + n * n / 2) / (n * n);
    }
  }
  free(sums);
  return small;
}
