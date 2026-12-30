#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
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
static void MoveToSpace(NSWindow *w) {
    LoadSL();
    if (!gSpace) gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
    if (gSpace && w.windowNumber > 0) pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], gSpace);
}

static uintptr_t PrivateSymbol(const char *image, const char *wanted) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *path = _dyld_get_image_name(i), *file = path ? strrchr(path, '/') : NULL;
        if (!file || strcmp(file + 1, image) != 0) continue;
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct symtab_command *tab = NULL; uintptr_t linkedit = 0;
        const struct load_command *c = (const void *)(h + 1);
        for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) {
            if (c->cmd == LC_SYMTAB) tab = (const void *)c;
            else if (c->cmd == LC_SEGMENT_64 && strcmp(((const struct segment_command_64 *)c)->segname, SEG_LINKEDIT) == 0)
                linkedit = ((const struct segment_command_64 *)c)->vmaddr + slide - ((const struct segment_command_64 *)c)->fileoff;
        }
        if (!tab || !linkedit) return 0;
        const struct nlist_64 *syms = (const void *)(linkedit + tab->symoff);
        const char *strs = (const char *)(linkedit + tab->stroff);
        for (uint32_t s = 0; s < tab->nsyms; s++) {
            if ((syms[s].n_type & N_TYPE) == N_SECT && strcmp(strs + syms[s].n_un.n_strx, wanted) == 0)
                return syms[s].n_value + slide;
        }
    }
    return 0;
}

// Firewall
static NSPasteboard *gPrivatePB;
static NSPasteboard *SwizGeneralPB(id self, SEL _cmd) {
    if (!gPrivatePB) gPrivatePB = [NSPasteboard pasteboardWithUniqueName];
    return gPrivatePB;
}
static BOOL SwizOpenURL(NSWorkspace *self, SEL _cmd, NSURL *url) {
    fprintf(stderr, "[FIREWALL] BLOCKED NSWorkspace.openURL: %s\n", url.absoluteString.UTF8String);
    return YES;
}
static void SwizSetBadge(NSDockTile *self, SEL _cmd, NSString *label) {
    fprintf(stderr, "[FIREWALL] BLOCKED NSDockTile.badgeLabel = \"%s\"\n", label.UTF8String ?: "(nil)");
}

// Keep NSStatusItem hidden from real menu bar, and catch WindowMenuBarExtraBehavior when SwiftUI installs its delegate!
static NSStatusItem *gStatusItem = nil;
static id gBehavior = nil;

static NSStatusItem *(*origSI)(id, SEL, CGFloat);
static NSStatusItem *SwizSI(NSStatusBar *self, SEL _cmd, CGFloat l) {
    NSStatusItem *it = origSI(self, _cmd, l);
    it.visible = NO;
    gStatusItem = it;
    return it;
}
static void (*origSetVis)(id, SEL, BOOL);
static void SwizSetVis(NSStatusItem *self, SEL _cmd, BOOL v) { origSetVis(self, _cmd, NO); }


static void (*origAddObs)(id, SEL, id, SEL, NSNotificationName, id);
static void SwizAddObs(NSNotificationCenter *self, SEL _cmd, id obs, SEL sel, NSNotificationName name, id obj) {
    if (obs && strstr(class_getName([obs class]), "WindowMenuBarExtraBehavior")) {
        gBehavior = obs;
        fprintf(stderr, "[MENUBAR] CAUGHT WindowMenuBarExtraBehavior=%p via NSNotificationCenter!\n", obs);
    }
    origAddObs(self, _cmd, obs, sel, name, obj);
}
static void (*origKVO)(id, SEL, NSObject *, NSString *, NSKeyValueObservingOptions, void *);
static void SwizKVO(NSObject *self, SEL _cmd, NSObject *obs, NSString *kp, NSKeyValueObservingOptions opts, void *ctx) {
    if (obs && strstr(class_getName([obs class]), "WindowMenuBarExtraBehavior")) {
        gBehavior = obs;
        fprintf(stderr, "[MENUBAR] CAUGHT WindowMenuBarExtraBehavior=%p via KVO(%s)!\n", obs, kp.UTF8String);
    }
    origKVO(self, _cmd, obs, kp, opts, ctx);
}
static void (*origSetDel)(id, SEL, id);
static void SwizSetDel(id self, SEL _cmd, id del) {
    if (del && strstr(class_getName([del class]), "WindowMenuBarExtraBehavior")) {
        gBehavior = del;
        fprintf(stderr, "[MENUBAR] CAUGHT WindowMenuBarExtraBehavior=%p via NSStatusItem delegate!\n", del);
    }
    origSetDel(self, _cmd, del);
}

// Also hook -[NSWindow setFrame:display:] on MenuBarExtraWindow so it stays at a clean on-display coordinate (e.g. 400, 600) on our private Space!
static void (*origOrderBack)(id, SEL, id);
static void SwizOrder(NSWindow *self, SEL _cmd, id s) {
    if (strstr(class_getName(self.class), "MenuBarExtraWindow")) {
        NSRect f = self.frame;
        if (f.origin.x < 100 || f.origin.y < 100) [self setFrameOrigin:NSMakePoint(400, 600)];
    }
    origOrderBack(self, @selector(orderBack:), s);
    MoveToSpace(self);
}
static void SwizOrderReg(NSWindow *self, SEL _cmd) { SwizOrder(self, _cmd, nil); }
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
    origSI = (void *)method_setImplementation(class_getInstanceMethod(NSStatusBar.class, @selector(statusItemWithLength:)), (IMP)SwizSI);
    origSetVis = (void *)method_setImplementation(class_getInstanceMethod(NSStatusItem.class, @selector(setVisible:)), (IMP)SwizSetVis);
    origAddObs = (void *)method_setImplementation(class_getInstanceMethod(NSNotificationCenter.class, @selector(addObserver:selector:name:object:)), (IMP)SwizAddObs);
    origKVO = (void *)method_setImplementation(class_getInstanceMethod(NSObject.class, @selector(addObserver:forKeyPath:options:context:)), (IMP)SwizKVO);
    // Also scan NSStatusItem's methods for anything matching Expanded/Delegate/Behavior!
    unsigned int mc = 0; Method *ms = class_copyMethodList(NSStatusItem.class, &mc);
    for (unsigned int i = 0; i < mc; i++) {
        const char *mn = sel_getName(method_getName(ms[i]));
        if (strcasestr(mn, "expanded") || strcasestr(mn, "delegate")) {
            fprintf(stderr, "[MENUBAR] NSStatusItem method: %s\n", mn);
        }
    }
    free(ms);
    // Catch setDelegate: on NSStatusItem (or _setDelegate:)
    SEL delSels[] = { NSSelectorFromString(@"setDelegate:"), NSSelectorFromString(@"_setDelegate:") };
    for (int i = 0; i < 2; i++) {
        Method m = class_getInstanceMethod(NSStatusItem.class, delSels[i]);
        if (m) origSetDel = (void *)method_setImplementation(m, (IMP)SwizSetDel);
    }

    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFrontRegardless)), (IMP)SwizOrderReg);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)RetNO1);
    SEL s[] = { NSSelectorFromString(@"_hasActiveAppearance"), NSSelectorFromString(@"_hasActiveControls"), @selector(isKeyWindow), @selector(isMainWindow) };
    for (int i = 0; i < 4; i++) { Method m = class_getInstanceMethod(NSWindow.class, s[i]); if (m) method_setImplementation(m, (IMP)RetYES); }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)RetYES);

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            // If delegate hook didn't catch it, grab it via KVC or ivar on gStatusItem!
            if (!gBehavior && gStatusItem) {
                SEL getDel = NSSelectorFromString(@"expandedInterfaceDelegate");
                if ([gStatusItem respondsToSelector:getDel]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
                    gBehavior = [gStatusItem performSelector:getDel];
#pragma clang diagnostic pop
                }
            }
            fprintf(stderr, "[MENUBAR] gBehavior=%p (%s)\n", gBehavior, gBehavior ? class_getName([gBehavior class]) : "nil");
            if (gBehavior) {
                // Call SwiftUI's WindowMenuBarExtraBehavior.show() directly!
                uintptr_t showAddr = PrivateSymbol("SwiftUI", "_$s7SwiftUI26WindowMenuBarExtraBehaviorC4show33_7D54D4D02B8EB250B9BD6E7FA0E06531LLyyF");
                fprintf(stderr, "[MENUBAR] WindowMenuBarExtraBehavior.show() = 0x%lx\n", (unsigned long)showAddr);
                if (showAddr) {
                    typedef __attribute__((swiftcall)) void (*ShowFn)(__attribute__((swift_context)) void *self);
                    ((ShowFn)showAddr)((__bridge void *)gBehavior);
                }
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

                NSWindow *mbWin = nil;
                for (NSWindow *w in NSApp.windows) {
                    fprintf(stderr, "[MENUBAR] win=%s vis=%d frame=%s\n", class_getName(w.class), w.isVisible, NSStringFromRect(w.frame).UTF8String);
                    if (strstr(class_getName(w.class), "MenuBarExtraWindow")) mbWin = w;
                }
                if (mbWin) {
                    [mbWin setFrameOrigin:NSMakePoint(400, 600)];
                    MoveToSpace(mbWin);
                    id btn = FindByID(mbWin, [NSMutableSet set], @"mbActionBtn");
                    fprintf(stderr, "[MENUBAR] mbActionBtn found=%d\n", btn != nil);
                    [btn accessibilityPerformPress];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        fprintf(stderr, "[FIREWALL] Isolated pasteboard = \"%s\"\n",
                                [gPrivatePB stringForType:NSPasteboardTypeString].UTF8String ?: "(nil)");
                        uint32_t wid = (uint32_t)mbWin.windowNumber;
                        CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
                        if (imgs && CFArrayGetCount(imgs) > 0) {
                            CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
                            NSString *p = [@(getenv("MB_OUT_DIR") ?: "/tmp") stringByAppendingPathComponent:@"menubar-extra.png"];
                            CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
                            CGImageDestinationAddImage(d, img, NULL);
                            CGImageDestinationFinalize(d);
                            CFRelease(d);
                            fprintf(stderr, "[MENUBAR] VICTORY! Captured MenuBarExtra %zux%zu -> %s\n", CGImageGetWidth(img), CGImageGetHeight(img), p.UTF8String);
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
