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

// 1. Virtual NSPasteboard (isolated! NEVER touches user's real macOS clipboard!)
static NSPasteboard *gPrivatePB;
static NSPasteboard *(*origGeneralPB)(id, SEL);
static NSPasteboard *SwizGeneralPB(id self, SEL _cmd) {
    if (!gPrivatePB) gPrivatePB = [NSPasteboard pasteboardWithUniqueName];
    return gPrivatePB;
}

// 2. Effects Ledger: intercept NSWorkspace.openURL:, NSDockTile.setBadgeLabel:, NSStatusBar!
static BOOL SwizOpenURL(NSWorkspace *self, SEL _cmd, NSURL *url) {
    fprintf(stderr, "[FIREWALL] BLOCKED & RECORDED NSWorkspace.openURL: %s\n", url.absoluteString.UTF8String);
    fflush(stderr);
    return YES;
}
static void SwizSetBadge(NSDockTile *self, SEL _cmd, NSString *label) {
    fprintf(stderr, "[FIREWALL] BLOCKED & RECORDED NSDockTile.badgeLabel = \"%s\"\n", label.UTF8String ?: "(nil)");
    fflush(stderr);
}

// 3. Intercept NSStatusBar.statusItemWithLength: — hide real status bar icon & capture button!
static NSMutableArray<NSStatusItem *> *gStatusItems;
static NSStatusItem *(*origStatusItem)(id, SEL, CGFloat);
static NSStatusItem *SwizStatusItem(NSStatusBar *self, SEL _cmd, CGFloat len) {
    NSStatusItem *item = origStatusItem(self, _cmd, len);
    item.visible = NO; // NEVER pollutes user's real top menu bar!
    if (!gStatusItems) gStatusItems = [NSMutableArray array];
    [gStatusItems addObject:item];
    fprintf(stderr, "[MENUBAR] Intercepted NSStatusItem=%p (hidden from real menu bar!)\n", item);
    fflush(stderr);
    return item;
}
// Keep visible=NO even if SwiftUI sets visible=YES!
static void (*origSetVisible)(id, SEL, BOOL);
static void SwizSetVisible(NSStatusItem *self, SEL _cmd, BOOL vis) {
    origSetVisible(self, _cmd, NO);
}

static void (*origOrderBack)(id, SEL, id);
static void SwizOrder(NSWindow *self, SEL _cmd, id s) {
    LoadSL();
    if (!gSpace) gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
    origOrderBack(self, @selector(orderBack:), s);
    if (gSpace && self.windowNumber > 0) pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(self.windowNumber)], gSpace);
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
static void FirewallInit(void) {
    origGeneralPB = (void *)method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)), (IMP)SwizGeneralPB);
    method_setImplementation(class_getInstanceMethod(NSWorkspace.class, @selector(openURL:)), (IMP)SwizOpenURL);
    method_setImplementation(class_getInstanceMethod(NSDockTile.class, @selector(setBadgeLabel:)), (IMP)SwizSetBadge);
    origStatusItem = (void *)method_setImplementation(class_getInstanceMethod(NSStatusBar.class, @selector(statusItemWithLength:)), (IMP)SwizStatusItem);
    origSetVisible = (void *)method_setImplementation(class_getInstanceMethod(NSStatusItem.class, @selector(setVisible:)), (IMP)SwizSetVisible);

    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)RetNO1);
    SEL s[] = { NSSelectorFromString(@"_hasActiveAppearance"), NSSelectorFromString(@"_hasActiveControls"), @selector(isKeyWindow), @selector(isMainWindow) };
    for (int i = 0; i < 4; i++) { Method m = class_getInstanceMethod(NSWindow.class, s[i]); if (m) method_setImplementation(m, (IMP)RetYES); }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)RetYES);

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            NSString *outDir = @(getenv("MB_OUT_DIR") ?: "/tmp");
            NSStatusItem *item = gStatusItems.firstObject;
            fprintf(stderr, "[MENUBAR] Captured %lu statusItem(s), triggering button.performClick!\n", (unsigned long)gStatusItems.count);
            // Trigger MenuBarExtra window by invoking statusItem.button's action!
            if (item.button.target && item.button.action) {
                [NSApp sendAction:item.button.action to:item.button.target from:item.button];
            } else {
                [item.button performClick:nil];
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
                    if (w.isVisible && w.frame.size.width > 100 && w.frame.size.height > 60) {
                        popWin = w;
                    }
                }
                if (popWin) {
                    LoadSL();
                    if (!gSpace) gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
                    pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(popWin.windowNumber)], gSpace);
                    // Click button inside MenuBarExtra popover!
                    id btn = FindByID(popWin, [NSMutableSet set], @"mbActionBtn");
                    fprintf(stderr, "[MENUBAR] mbActionBtn found=%d\n", btn != nil);
                    [btn accessibilityPerformPress];

                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        fprintf(stderr, "[FIREWALL] Isolated pasteboard string = \"%s\"\n",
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
                            fprintf(stderr, "[MENUBAR] CAPTURED MenuBarExtra popover %zux%zu -> %s\n", CGImageGetWidth(img), CGImageGetHeight(img), p.UTF8String);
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
