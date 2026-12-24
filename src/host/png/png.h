// png.h — screenshots as PNG files, several times faster than ImageIO: strips of rows are compressed at the same time.
// Any PNG reader takes them as one stream.
#pragma once
#import <Foundation/Foundation.h>
// `scale` (pixels per point) goes in as the density, 72 dpi for 1.
NSData *SRPNG(const uint8_t *bgra, size_t width, size_t height, size_t rowBytes, double scale);
// 1/n as large, each pixel the mean of n by n of them (four bytes each, no padding, to be freed).
uint8_t *SRShrunk(const uint8_t *pixels, size_t width, size_t height, size_t rowBytes, size_t n);
