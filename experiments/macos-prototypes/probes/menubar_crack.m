#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
typedef uint64_t CGSSpaceID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static CGSSpaceID (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSSpaceDestroy)(CGSConnectionID, CGSSpaceID);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, CGSSpaceID);
static CFArrayRef (*pSLSHWCaptureWindowList)(CGSConnectionID, uint32_t *, int, uint32_t);
static CGSSpaceID gSpace = 0;
static NSWindow *gAnchorWin = nil;

static void LoadSL(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
        pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
        pSLSSpaceDestroy = dlsym(sl, "SLSSpaceDestroy");
        pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");
        pSLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");
    });
}

static void MoveToSpace(NSWindow *w) {
    LoadSL();
    if (!gSpace) gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
    if (gSpace && w.windowNumber > 0) {
        pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], gSpace);
    }
}

// Virtual NSPasteboard + Effects Firewall
static NSPasteboard *gPrivatePB;
static NSPasteboard *SwizGeneralPB(id self, SEL _cmd) {
    if (!gPrivatePB) gPrivatePB = [NSPasteboard pasteboardWithUniqueName];
    return gPrivatePB;
}
static BOOL SwizOpenURL(NSWorkspace *self, SEL _cmd, NSURL *url) {
    fprintf(stderr, "[FIREWALL] BLOCKED & RECORDED NSWorkspace.openURL: %s\n", url.absoluteString.UTF8String);
    fflush(stderr);
    return YES;
}
static void SwizSetBadge(NSDockTile *self, SEL _cmd, NSString *label) {
    fprintf(stderr, "[FIREWALL] BLOCKED & RECORDED NSDockTile.badgeLabel = \"%s\"\n", label.UTF8String ?: "(nil)");
    fflush(stderr);
}

// Intercept NSStatusBar & keep icon off user's real menu bar!
static NSMutableArray<NSStatusItem *> *gItems;
static NSStatusItem *(*origStatusItem)(id, SEL, CGFloat);
static NSStatusItem *SwizStatusItem(NSStatusBar *self, SEL _cmd, CGFloat len) {
    NSStatusItem *it = origStatusItem(self, _cmd, len);
    it.visible = NO;
    if (!gItems) gItems = [NSMutableArray array];
    [gItems addObject:it];
    return it;
}
static void (*origSetVis)(id, SEL, BOOL);
static void SwizSetVis(NSStatusItem *self, SEL _cmd, BOOL v) { origSetVis(self, _cmd, NO); }

// KEY CRACK: Intercept -[NSStatusItem button] window / -[NSPopover showRelativeToRect:ofView:preferredEdge:]
// AND -[NSWindow _setFrameCommon:display:fromServer:] / makeKeyAndOrderFront / orderFront!
static void (*origPopShow)(id, SEL, NSRect, NSView *, NSRectEdge);
static void SwizPopShow(NSPopover *self, SEL _cmd, NSRect rect, NSView *view, NSRectEdge edge) {
    fprintf(stderr, "[MENUBAR] NSPopover.showRelativeToRect intercepted! origView=%s win=%s\n",
            NSStringFromClass(view.class).UTF8String, NSStringFromClass(view.window.class).UTF8String);
    if (!gAnchorWin) {
        gAnchorWin = [[NSWindow alloc] initWithContentRect:NSMakeRect(400, 600, 32, 24)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
        [gAnchorWin orderBack:nil];
        MoveToSpace(gAnchorWin);
    }
    origPopShow(self, _cmd, gAnchorWin.contentView.bounds, gAnchorWin.contentView, NSRectEdgeMinY);
}

static void (*origOrderBack)(id, SEL, id);
static void SwizOrder(NSWindow *self, SEL _cmd, id s) {
    origOrderBack(self, @selector(orderBack:), s);
    MoveToSpace(self);
}
static void SwizOrderReg(NSWindow *self, SEL _cmd) {
    origOrderBack(self, @selector(orderBack:), nil);
    MoveToSpace(self);
}
static BOOL RetYES(id s, SEL c) { return YES; }
static BOOL RetNO1(id s, SEL c, BOOL f) { return NO; }

static id FindByID(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) return nil;
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) return el;
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) { id f = FindByID(c, seen, ident); if (f) return f; }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) { id f = FindByID(c, seen, ident); if (f) return f; }
    }
    return nil;
}

__attribute__((constructor))
static void Init(void) {
    method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)), (IMP)SwizGeneralPB);
    method_setImplementation(class_getInstanceMethod(NSWorkspace.class, @selector(openURL:)), (IMP)SwizOpenURL);
    method_setImplementation(class_getInstanceMethod(NSDockTile.class, @selector(setBadgeLabel:)), (IMP)SwizSetBadge);
    origStatusItem = (void *)method_setImplementation(class_getInstanceMethod(NSStatusBar.class, @selector(statusItemWithLength:)), (IMP)SwizStatusItem);
    origSetVis = (void *)method_setImplementation(class_getInstanceMethod(NSStatusItem.class, @selector(setVisible:)), (IMP)SwizSetVis);
    origPopShow = (void *)method_setImplementation(class_getInstanceMethod(NSPopover.class, @selector(showRelativeToRect:ofView:preferredEdge:)), (IMP)SwizPopShow);

    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFrontRegardless)), (IMP)SwizOrderReg);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)RetNO1);
    SEL s[] = { NSSelectorFromString(@"_hasActiveAppearance"), NSSelectorFromString(@"_hasActiveControls"), @selector(isKeyWindow), @selector(isMainWindow) };
    for (int i = 0; i < 4; i++) { Method m = class_getInstanceMethod(NSWindow.class, s[i]); if (m) method_setImplementation(m, (IMP)RetYES); }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)RetYES);

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *outDir = @(getenv("MB_OUT_DIR") ?: "/tmp");
            NSStatusItem *it = gItems.firstObject;
            // Give the statusItem's window a valid non-zero frame on our private Space BEFORE clicking!
            if (it.button.window) {
                [it.button.window setFrame:NSMakeRect(400, 700, 32, 24) display:NO];
                MoveToSpace(it.button.window);
            }
            // Synthesize mouseDown directly on item.button!
            fprintf(stderr, "[MENUBAR] button=%s target=%s action=%s\n", NSStringFromClass(it.button.class).UTF8String, NSStringFromClass([it.button.target class]).UTF8String, sel_getName(it.button.action));
            NSEvent *md = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                             location:NSMakePoint(16, 12)
                                        modifierFlags:0
                                            timestamp:NSProcessInfo.processInfo.systemUptime
                                         windowNumber:it.button.window.windowNumber
                                              context:nil eventNumber:1 clickCount:1 pressure:1.0];
            [it.button mouseDown:md];
            if (it.button.target && it.button.action) {
                [NSApp sendAction:it.button.action to:it.button.target from:it.button];
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                    [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
                }
                AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
                CFTypeRef tw = NULL; AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tw);
                if (tw) CFRelease(tw); CFRelease(selfApp);

                NSWindow *popWin = nil;
                for (NSWindow *w in NSApp.windows) {
                    fprintf(stderr, "[MENUBAR] win=%s vis=%d frame=%s\n",
                            NSStringFromClass(w.class).UTF8String, w.isVisible, NSStringFromRect(w.frame).UTF8String);
                    if (w != gAnchorWin && w.isVisible && w.frame.size.width > 100 && w.frame.size.height > 60) {
                        popWin = w;
                    }
                }
                if (popWin) {
                    MoveToSpace(popWin);
                    id btn = FindByID(popWin, [NSMutableSet set], @"mbActionBtn");
                    fprintf(stderr, "[MENUBAR] mbActionBtn found=%d\n", btn != nil);
                    [btn accessibilityPerformPress];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        fprintf(stderr, "[FIREWALL] Isolated pasteboard = \"%s\"\n",
                                [gPrivatePB stringForType:NSPasteboardTypeString].UTF8String ?: "(nil)");
                        uint32_t wid = (uint32_t)popWin.windowNumber;
                        CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
                        if (imgs && CFArrayGetCount(imgs) > 0) {
                            CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
                            NSString *p = [outDir stringByAppendingPathComponent:@"menubar-extra.png"];
                            CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                            CGImageDestinationAddImage(d, img, NULL);
                            CGImageDestinationFinalize(d);
                            CFRelease(d);
                            fprintf(stderr, "[MENUBAR] CAPTURED MenuBarExtra %zux%zu -> %s\n", CGImageGetWidth(img), CGImageGetHeight(img), p.UTF8String);
                            CFRelease(imgs);
                        }
                        fflush(stderr);
                        exit(0);
                    });
                } else {
                    fflush(stderr);
                    exit(0);
                }
            });
        });
    }];
    atexit_b(^{ if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace); });
}
