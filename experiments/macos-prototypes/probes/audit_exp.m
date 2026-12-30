#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

static int gTruncatedCount = 0;
static NSMutableSet<NSString *> *gTruncatedStrings;

// Hook CoreText truncation! SwiftUI & AppKit BOTH call CTLineCreateTruncatedLine when truncating text with "..."!
static CTLineRef MyCTLineCreateTruncatedLine(CTLineRef line, double width, CTLineTruncationType type, CTLineRef token) {
    CTLineRef res = CTLineCreateTruncatedLine(line, width, type, token);
    if (res && line) {
        double origW = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
        if (origW > width + 0.5) {
            gTruncatedCount++;
            // Also record glyph count difference!
            CFIndex origGlyphs = CTLineGetGlyphCount(line);
            CFIndex newGlyphs = CTLineGetGlyphCount(res);
            if (!gTruncatedStrings) gTruncatedStrings = [NSMutableSet set];
            [gTruncatedStrings addObject:[NSString stringWithFormat:@"origWidth=%.1fpt > avail=%.1fpt (glyphs %ld->%ld)",
                                          origW, width, (long)origGlyphs, (long)newGlyphs]];
        }
    }
    return res;
}
DYLD_INTERPOSE(MyCTLineCreateTruncatedLine, CTLineCreateTruncatedLine)

static BOOL CheckTruncatedAtWidth(NSWindow *w, CGFloat width) {
    gTruncatedCount = 0;
    [gTruncatedStrings removeAllObjects];
    [w setContentSize:NSMakeSize(width, 240)];
    [w.contentView setNeedsLayout:YES];
    [w.contentView setNeedsDisplay:YES];
    [w layoutIfNeeded];
    [w displayIfNeeded];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.08]];
    return gTruncatedCount > 0;
}

__attribute__((constructor))
static void AuditInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) {
            [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
            [w orderBack:nil];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSWindow *w = nil;
            for (NSWindow *win in NSApp.windows) { if (win.frame.size.width > 200) { w = win; break; } }

            // 1. Test wide vs narrow & bisect exact breaking width!
            BOOL wideTrunc = CheckTruncatedAtWidth(w, 800);
            BOOL narrowTrunc = CheckTruncatedAtWidth(w, 320);
            fprintf(stderr, "[AUDIT] width=800 truncated=%d | width=320 truncated=%d (%s)\n",
                    wideTrunc, narrowTrunc, [gTruncatedStrings.allObjects componentsJoinedByString:@"; "].UTF8String);

            if (!wideTrunc && narrowTrunc) {
                CGFloat lo = 320, hi = 800;
                for (int iter = 0; iter < 10; iter++) {
                    CGFloat mid = floor((lo + hi) / 2.0);
                    if (CheckTruncatedAtWidth(w, mid)) lo = mid;
                    else hi = mid;
                }
                fprintf(stderr, "[AUDIT] BISECTED EXACT TRUNCATION THRESHOLD: truncates <= %.0f pt, clean >= %.0f pt!\n", lo, hi);
            }

            // 2. Check AppKit hasAmbiguousLayout
            fprintf(stderr, "[AUDIT] hasAmbiguousLayout=%d\n", w.contentView.hasAmbiguousLayout);

            fflush(stderr);
            exit(0);
        });
    }];
}
