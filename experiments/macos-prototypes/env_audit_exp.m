// Prototype C: macOS Environment Matrix (Legacy Always-Visible Scrollbars, Reduce Transparency, Locale),
// Menu Keyboard Shortcut Collision Audit, Cursor Shape Verification (NSCursor), and "Who Ate My Event?" hitTest trace!
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static uint64_t (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, uint64_t);
static CFArrayRef (*pSLSHWCaptureWindowList)(CGSConnectionID, uint32_t *, int, uint32_t);

// Environment overrides controlled by env vars
static BOOL gForceLegacyScrollbars = NO;
static BOOL gForceReduceTransparency = NO;

static NSScrollerStyle SwizPreferredScrollerStyle(id self, SEL _cmd) {
    return gForceLegacyScrollbars ? NSScrollerStyleLegacy : NSScrollerStyleOverlay;
}
static BOOL SwizReduceTransparency(id self, SEL _cmd) {
    return gForceReduceTransparency;
}

// Track cursor pushes & sets cleanly!
static NSString *gLastCursorName = @"arrow";
static void (*origCursorPush)(id, SEL);
static void (*origCursorSet)(id, SEL);
static NSString *NameForCursor(NSCursor *c) {
    if (c == NSCursor.pointingHandCursor) { return @"pointingHand"; }
    if (c == NSCursor.IBeamCursor) { return @"IBeam"; }
    if (c == NSCursor.resizeLeftRightCursor) { return @"resizeLeftRight"; }
    if (c == NSCursor.arrowCursor) { return @"arrow"; }
    return [c description];
}
static void SwizCursorPush(NSCursor *self, SEL _cmd) {
    gLastCursorName = NameForCursor(self);
    origCursorPush(self, _cmd);
}
static void SwizCursorSet(NSCursor *self, SEL _cmd) {
    gLastCursorName = NameForCursor(self);
    origCursorSet(self, _cmd);
}

// Walk NSMenu tree to detect duplicate keyboard shortcut collisions!
static void WalkMenu(NSMenu *menu, NSString *path, NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *byKey, NSMutableArray<NSString *> *disabled) {
    for (NSMenuItem *it in menu.itemArray) {
        if (it.isSeparatorItem) { continue; }
        NSString *full = path.length ? [NSString stringWithFormat:@"%@ > %@", path, it.title] : it.title;
        if (it.hasSubmenu) {
            WalkMenu(it.submenu, full, byKey, disabled);
        } else {
            if (it.keyEquivalent.length > 0) {
                NSUInteger mods = it.keyEquivalentModifierMask & NSEventModifierFlagDeviceIndependentFlagsMask;
                NSMutableString *ks = [NSMutableString string];
                if (mods & NSEventModifierFlagControl) { [ks appendString:@"⌃"]; }
                if (mods & NSEventModifierFlagOption) { [ks appendString:@"⌥"]; }
                if (mods & NSEventModifierFlagShift) { [ks appendString:@"⇧"]; }
                if (mods & NSEventModifierFlagCommand) { [ks appendString:@"⌘"]; }
                [ks appendString:it.keyEquivalent.uppercaseString];
                if (!byKey[ks]) { byKey[ks] = [NSMutableArray array]; }
                [byKey[ks] addObject:full];
            }
            if (!it.isEnabled) {
                [disabled addObject:full];
            }
        }
    }
}

static id FindByID(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) { return nil; }
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) {
        return el;
    }
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) {
            id f = FindByID(c, seen, ident);
            if (f) { return f; }
        }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) {
            id f = FindByID(c, seen, ident);
            if (f) { return f; }
        }
    }
    return nil;
}

static void CollectScrollViews(NSView *v, NSMutableArray<NSScrollView *> *out) {
    if ([v isKindOfClass:NSScrollView.class]) { [out addObject:(NSScrollView *)v]; }
    for (NSView *sub in v.subviews) { CollectScrollViews(sub, out); }
}

static NSPoint gFakeMouseWinPt = {0, 0};
static NSPoint SwizMouseLoc(id self, SEL _cmd) { return gFakeMouseWinPt; }

__attribute__((constructor))
static void Init(void) {
    gForceLegacyScrollbars = (getenv("SIMRUN_LEGACY_SCROLLBARS") && strcmp(getenv("SIMRUN_LEGACY_SCROLLBARS"), "1") == 0);
    gForceReduceTransparency = (getenv("SIMRUN_REDUCE_TRANSPARENCY") && strcmp(getenv("SIMRUN_REDUCE_TRANSPARENCY"), "1") == 0);

    if (gForceLegacyScrollbars) {
        method_setImplementation(class_getClassMethod(NSScroller.class, @selector(preferredScrollerStyle)), (IMP)SwizPreferredScrollerStyle);
    }
    if (gForceReduceTransparency) {
        method_setImplementation(class_getInstanceMethod(NSWorkspace.class, @selector(accessibilityDisplayShouldReduceTransparency)), (IMP)SwizReduceTransparency);
    }
    Method mPush = class_getInstanceMethod(NSCursor.class, @selector(push));
    origCursorPush = (void *)method_getImplementation(mPush);
    method_setImplementation(mPush, (IMP)SwizCursorPush);
    Method mSet = class_getInstanceMethod(NSCursor.class, @selector(set));
    origCursorSet = (void *)method_getImplementation(mSet);
    method_setImplementation(mSet, (IMP)SwizCursorSet);

    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
    pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
    pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");
    pSLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        uint64_t space = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
        for (NSWindow *w in NSApp.windows) {
            pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], space);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
            }
            AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
            CFTypeRef tw = NULL;
            AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tw);
            if (tw) { CFRelease(tw); }
            CFRelease(selfApp);

            NSWindow *w = NSApp.windows.firstObject;
            // Force NSScrollViews to adopt our legacy scrollbar style when requested
            NSMutableArray<NSScrollView *> *svs = [NSMutableArray array];
            CollectScrollViews(w.contentView, svs);
            for (NSScrollView *sv in svs) {
                if (gForceLegacyScrollbars) {
                    sv.scrollerStyle = NSScrollerStyleLegacy;
                    sv.autohidesScrollers = NO;
                    sv.hasVerticalScroller = YES;
                }
                [sv tile];
                fprintf(stderr, "[ENV:SCROLLBAR] style=%ld docVisibleW=%.1f scrollFrameW=%.1f (stolen=%.1fpt)\n",
                    (long)sv.scrollerStyle, sv.documentVisibleRect.size.width, sv.frame.size.width,
                    sv.frame.size.width - sv.documentVisibleRect.size.width);
            }

            id priceEl = FindByID(w, [NSMutableSet set], @"priceLabel");
            id priceVal = [priceEl respondsToSelector:@selector(accessibilityValue)] ? [priceEl accessibilityValue] : @"";
            fprintf(stderr, "[ENV:LOCALE] priceLabel=\"%s\" reduceTransparency=%d\n",
                [priceVal description].UTF8String, [NSWorkspace.sharedWorkspace accessibilityDisplayShouldReduceTransparency]);

            // 1. Capture PNG for environment matrix comparison
            const char *outPng = getenv("ENV_OUT_PNG");
            if (outPng && outPng[0]) {
                [w displayIfNeeded];
                uint32_t wid = (uint32_t)w.windowNumber;
                CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
                if (imgs && CFArrayGetCount(imgs) > 0) {
                    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
                    CGImageDestinationRef dst = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(outPng)], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                    CGImageDestinationAddImage(dst, img, nil);
                    CGImageDestinationFinalize(dst);
                    CFRelease(dst);
                    fprintf(stderr, "[ENV:CAPTURE] %s (%zux%zu)\n", outPng, CGImageGetWidth(img), CGImageGetHeight(img));
                }
                if (imgs) { CFRelease(imgs); }
            }

            // 2. Menu Shortcut Collision Audit
            NSMutableDictionary *byKey = [NSMutableDictionary dictionary];
            NSMutableArray *disabled = [NSMutableArray array];
            if (NSApp.mainMenu) {
                WalkMenu(NSApp.mainMenu, @"", byKey, disabled);
            }
            fprintf(stderr, "\n=== [AUDIT:MENU-SHORTCUT-COLLISIONS] ===\n");
            for (NSString *ks in [byKey.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                NSArray *items = byKey[ks];
                if (items.count > 1) {
                    fprintf(stderr, "  [COLLISION!] %s claimed by %lu items: %s\n",
                        ks.UTF8String, (unsigned long)items.count, [[items componentsJoinedByString:@"  <-->  "] UTF8String]);
                }
            }
            fprintf(stderr, "  Disabled menu items: %s\n", [[disabled componentsJoinedByString:@", "] UTF8String]);

            // 3. Cursor Shape Audit via synthetic hover on #docsLink
            id linkEl = FindByID(w, [NSMutableSet set], @"docsLink");
            if (linkEl && [linkEl respondsToSelector:@selector(accessibilityFrame)]) {
                NSRect lf = [linkEl accessibilityFrame];
                NSPoint winPt = NSMakePoint(NSMidX(lf) - w.frame.origin.x, NSMidY(lf) - w.frame.origin.y);
                gFakeMouseWinPt = NSMakePoint(NSMidX(lf), NSMidY(lf));
                method_setImplementation(class_getClassMethod(NSEvent.class, @selector(mouseLocation)), (IMP)SwizMouseLoc);
                NSEvent *ev = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:winPt modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil eventNumber:1 clickCount:0 pressure:0];
                [w sendEvent:ev];
                // Also notify tracking areas directly
                for (NSTrackingArea *ta in w.contentView.trackingAreas) {
                    if ([ta.owner respondsToSelector:@selector(mouseMoved:)]) {
                        [ta.owner mouseMoved:ev];
                    }
                }
                fprintf(stderr, "\n=== [AUDIT:CURSOR-SHAPE] ===\n");
                fprintf(stderr, "  Hover #docsLink at (%.1f, %.1f) -> NSCursor=%s\n", winPt.x, winPt.y, gLastCursorName.UTF8String);
            }

            // 4. "Who Ate My Event?" — click/hitTest audit on #deleteBtn vs #sneakyOverlay!
            id delEl = FindByID(w, [NSMutableSet set], @"deleteBtn");
            id ovEl = FindByID(w, [NSMutableSet set], @"sneakyOverlay");
            fprintf(stderr, "\n=== [AUDIT:WHO-ATE-MY-EVENT] ===\n");
            if (delEl && [delEl respondsToSelector:@selector(accessibilityFrame)]) {
                NSRect df = [delEl accessibilityFrame];
                NSPoint centerScreen = NSMakePoint(NSMidX(df), NSMidY(df));
                NSPoint centerWin = NSMakePoint(centerScreen.x - w.frame.origin.x, centerScreen.y - w.frame.origin.y);
                NSView *hitView = [w.contentView.superview hitTest:centerWin];
                id axHit = [w accessibilityHitTest:centerScreen];
                NSString *axHitID = [axHit respondsToSelector:@selector(accessibilityIdentifier)] ? ([axHit accessibilityIdentifier] ?: @"") : @"";
                NSString *axHitRole = [axHit respondsToSelector:@selector(accessibilityRole)] ? ([axHit accessibilityRole] ?: @"") : @"";
                fprintf(stderr, "  Target: #deleteBtn center=(%.1f, %.1f)\n", centerWin.x, centerWin.y);
                fprintf(stderr, "  NSView.hitTest -> <%s>\n", class_getName(hitView.class));
                fprintf(stderr, "  AX.hitTest     -> #%s (%s) [OCCLUDED=%d! sneakyOverlayExists=%d]\n",
                    axHitID.UTF8String, axHitRole.UTF8String, ![axHitID isEqualToString:@"deleteBtn"], ovEl != nil);
            }

            fflush(stderr);
            exit(0);
        });
    }];
}
