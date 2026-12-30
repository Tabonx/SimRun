#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <os/lock.h>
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

static uintptr_t PrivateSymbol(const char *image, const char *wanted) {
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *path = _dyld_get_image_name(i), *file = path ? strrchr(path, '/') : NULL;
        if (!file || strcmp(file + 1, image) != 0) continue;
        const struct mach_header_64 *h = (const void *)_dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const struct symtab_command *tab = NULL;
        uintptr_t linkedit = 0;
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

static NSUInteger InvalidateSwiftUIGraphs(void) {
    uintptr_t graphs = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph11_all_graphsE");
    uintptr_t lock = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph16_all_graphs_lockE");
    void (*markAll)(void *) = (void (*)(void *))PrivateSymbol("AttributeGraph", "__ZN2AG5Graph14value_mark_allEv");
    if (!graphs || !lock || !markAll) return 0;
    NSUInteger n = 0;
    os_unfair_lock_lock((os_unfair_lock_t)lock);
    for (void *g = *(void **)graphs; g; g = *(void **)g) {
        markAll(g);
        n++;
    }
    os_unfair_lock_unlock((os_unfair_lock_t)lock);
    return n;
}

static void RelayoutViews(NSView *v) {
    [v setNeedsLayout:YES];
    [v setNeedsDisplay:YES];
    for (NSView *sub in v.subviews) RelayoutViews(sub);
}

static BOOL CaptureWinToFD(NSWindow *w, int fd) {
    LoadSL();
    uint32_t wid = (uint32_t)w.windowNumber;
    CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
    if (!imgs || CFArrayGetCount(imgs) == 0) return NO;
    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef dest = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CFRelease(imgs);
    if (ok && fd >= 0) {
        ssize_t n = write(fd, data.bytes, data.length);
        fprintf(stderr, "[IPC-FD] wrote %zd/%lu PNG bytes to inherited fd=%d\n", n, (unsigned long)data.length, fd);
    }
    return ok;
}

static id FindBtn(id el, NSMutableSet *seen, NSString *title) {
    if (!el || [seen containsObject:el]) return nil;
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityTitle)] && [[el accessibilityTitle] isEqualToString:title]) return el;
    if ([el respondsToSelector:@selector(accessibilityLabel)] && [[el accessibilityLabel] isEqualToString:title]) return el;
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) { id f = FindBtn(c, seen, title); if (f) return f; }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) { id f = FindBtn(c, seen, title); if (f) return f; }
    }
    return nil;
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

__attribute__((constructor))
static void HRHarnessInit(void) {
    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)RetNO1);
    SEL s[] = { NSSelectorFromString(@"_hasActiveAppearance"), NSSelectorFromString(@"_hasActiveControls"), @selector(isKeyWindow), @selector(isMainWindow) };
    for (int i = 0; i < 4; i++) { Method m = class_getInstanceMethod(NSWindow.class, s[i]); if (m) method_setImplementation(m, (IMP)RetYES); }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)RetYES);

    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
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
            for (NSWindow *win in NSApp.windows) { if (win.frame.size.width > 200) { w = win; break; } }
            NSString *tmp = NSTemporaryDirectory(); // INSIDE sandbox container!
            fprintf(stderr, "[HR] sandbox tmp=%s\n", tmp.UTF8String);

            // Bump @State counter twice (7 -> 9) BEFORE hot reload!
            id btn = FindBtn(w.contentView, [NSMutableSet set], @"Bump");
            [btn accessibilityPerformPress];
            [btn accessibilityPerformPress];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                BOOL ok1 = CaptureWinToFD(w, 3);
                fprintf(stderr, "[HR] captured BEFORE ok=%d\n", ok1);

                // Now dlopen the Team-signed patch dylib from inside our sandbox container!
                NSString *patchPath = [tmp stringByAppendingPathComponent:@"libHRPatch.dylib"];
                void *h = dlopen(patchPath.fileSystemRepresentation, RTLD_NOW);
                fprintf(stderr, "[HR] dlopen(%s) -> %p err=%s\n", patchPath.UTF8String, h, h ? "OK" : dlerror());

                NSUInteger gcount = InvalidateSwiftUIGraphs();
                RelayoutViews(w.contentView);
                [w displayIfNeeded];
                fprintf(stderr, "[HR] invalidated %lu AttributeGraphs & relaid out!\n", (unsigned long)gcount);
                fflush(stderr);

                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    BOOL ok2 = CaptureWinToFD(w, 4);
                    fprintf(stderr, "[HR] captured AFTER ok=%d\n", ok2);
                    fflush(stderr);
                    exit(0);
                });
            });
        });
    }];

    atexit_b(^{ if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace); });
}
