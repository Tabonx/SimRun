// contrast.h — the color of the letters or the symbol that a layer draws, of what is behind them, and their contrast (docs/inspect.md).
#pragma once
#import "layermirror.h"

// As `picture` of the whole screen, or `why` there is none, shows it: { color, background, contrast } with colors as #RRGGBB, or
// { unknown: why }. nil: the layer draws neither letters nor a symbol.
NSDictionary *SRContrastOf(SRLayerMirror *mirror, NSNumber *nid, CGImageRef picture, NSString *why);
NSString *SRSaidOfContrast(NSDictionary *contrast);   // for the line of the layer
