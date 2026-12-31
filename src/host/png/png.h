// png.h — screenshots as PNG files, several times faster than ImageIO: strips of rows are compressed, and read again, at the
// same time. Any PNG reader takes them as one stream.
#pragma once
#import <Foundation/Foundation.h>
// `scale` (pixels per point) goes in as the density, 72 dpi for 1. `windows`: of a macOS app, not the screen of a device.
NSData *SRPNG(const uint8_t *bgra, size_t width, size_t height, size_t rowBytes, double scale, BOOL windows);
// The pixels (RGBX, sRGB, to be freed) of a file that SRPNG made; NULL for another.
uint8_t *SRPNGPixels(NSData *png, size_t *width, size_t *height, double *scale, BOOL *windows);
// 1/n as large, each pixel the mean of n by n of them (four bytes each, no padding, to be freed).
uint8_t *SRShrunk(const uint8_t *pixels, size_t width, size_t height, size_t rowBytes, size_t n);
