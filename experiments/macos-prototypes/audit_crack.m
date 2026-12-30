#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>

static void CollectAX(id el, NSMutableSet *seen, NSMutableArray *out) {
    if (!el || [seen containsObject:el]) return;
    [seen addObject:el];
    [out addObject:el];
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) CollectAX(c, seen, out);
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) CollectAX(c, seen, out);
    }
}

static NSString *CheckTruncation(NSWindow *w) {
    NSMutableArray *all = [NSMutableArray array];
    CollectAX(w.contentView, [NSMutableSet set], all);
    for (id el in all) {
        NSString *role = [el respondsToSelector:@selector(accessibilityRole)] ? [el accessibilityRole] : nil;
        if (![role isEqualToString:NSAccessibilityStaticTextRole]) continue;
        NSString *val = [el respondsToSelector:@selector(accessibilityValue)] ? [el accessibilityValue] : nil;
        if (![val isKindOfClass:NSString.class] || val.length < 4) continue;
        NSRect frame = [el respondsToSelector:@selector(accessibilityFrame)] ? [el accessibilityFrame] : NSZeroRect;
        if (frame.size.width <= 0) continue;

        // Ask NSAccessibility for the exact rendered NSAttributedString (with exact NSFont!)
        NSAttributedString *attr = nil;
        if ([el respondsToSelector:@selector(accessibilityAttributedStringForRange:)]) {
            attr = [el accessibilityAttributedStringForRange:NSMakeRange(0, val.length)];
        }
        CGFloat naturalW = attr.length ? [attr size].width : [val sizeWithAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13]}].width;
        // Also check single-line vs multi-line (height < 2x line height)
        CGFloat lineH = attr.length ? [attr size].height : 18.0;
        BOOL singleLine = frame.size.height < lineH * 1.6;
        if (singleLine && naturalW > frame.size.width + 2.0) {
            return [NSString stringWithFormat:@"TRUNCATED #%@ \"%@\" (needs %.1fpt, got %.1fpt, overflow=%.1fpt)",
                    [el respondsToSelector:@selector(accessibilityIdentifier)] ? [el accessibilityIdentifier] : @"",
                    val, naturalW, frame.size.width, naturalW - frame.size.width];
        }
    }
    return nil;
}

static NSString *SetWidthAndCheck(NSWindow *w, CGFloat width) {
    [w setContentSize:NSMakeSize(width, 240)];
    [w layoutIfNeeded];
    [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.06]];
    return CheckTruncation(w);
}

__attribute__((constructor))
static void AuditCrackInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) {
            [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
            [w orderBack:nil];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
            }
            AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
            CFTypeRef tw = NULL; AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tw);
            if (tw) CFRelease(tw); CFRelease(selfApp);

            NSWindow *w = nil;
            for (NSWindow *win in NSApp.windows) { if (win.isVisible && win.frame.size.width > 200) { w = win; break; } }

            NSString *rWide = SetWidthAndCheck(w, 800);
            NSString *rNarrow = SetWidthAndCheck(w, 320);
            fprintf(stderr, "[AUDIT] width=800 -> %s\n", rWide ? rWide.UTF8String : "CLEAN");
            fprintf(stderr, "[AUDIT] width=320 -> %s\n", rNarrow ? rNarrow.UTF8String : "CLEAN");

            if (!rWide && rNarrow) {
                CGFloat lo = 320, hi = 800;
                for (int i = 0; i < 10; i++) {
                    CGFloat mid = floor((lo + hi) / 2.0);
                    if (SetWidthAndCheck(w, mid)) lo = mid;
                    else hi = mid;
                }
                fprintf(stderr, "[AUDIT] EXACT BREAKING WIDTH BISECTED: truncates <= %.0f pt, clean >= %.0f pt!\n", lo, hi);
            }
            fflush(stderr);
            exit(0);
        });
    }];
}
