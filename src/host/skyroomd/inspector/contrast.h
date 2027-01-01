// contrast.h — the color of the letters or the symbol that a layer draws, of what is behind them, and their contrast (docs/inspect.md).
#pragma once
#import "layermirror.h"

typedef struct {
  uint8_t b, g, r, a;
} SRPixel;
NSData *SRPixelsOf(CGImageRef image);   // rows top down, premultiplied, sRGB
// Each connected shape of the pixels that are at least `least` opaque, as a letter or a dot: where its pixels are.
void SREachShape(NSData *pixels, size_t width, uint8_t least, void (^shape)(const size_t *at, size_t count));

// As `screen`, the pixels of a picture of the whole screen `across` wide, or `why` there is none, shows it: { color, background, contrast } with colors as #RRGGBB, or
// { unknown: why }. nil: the layer draws neither letters nor a symbol.
NSDictionary *SRContrastOf(SRLayerMirror *mirror, NSNumber *nid, NSData *screen, size_t across, NSString *why);
NSString *SRSaidOfContrast(NSDictionary *contrast);   // for the line of the layer
