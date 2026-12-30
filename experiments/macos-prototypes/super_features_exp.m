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

static void InvalidateAG(void) {
    uintptr_t graphs = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph11_all_graphsE");
    uintptr_t lock = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph16_all_graphs_lockE");
    void (*markAll)(void *) = (void (*)(void *))PrivateSymbol("AttributeGraph", "__ZN2AG5Graph14value_mark_allEv");
    if (!graphs || !lock || !markAll) return;
    os_unfair_lock_lock((os_unfair_lock_t)lock);
    for (void *g = *(void **)graphs; g; g = *(void **)g) markAll(g);
    os_unfair_lock_unlock((os_unfair_lock_t)lock);
}

// ---- BOSS 6: Live Localization Overlay (hot-switch en -> cs without restarting!) ----
static NSDictionary<NSString *, NSString *> *gStringsOverlay = nil;
static NSString *(*origLocStr)(id, SEL, NSString *, NSString *, NSString *);
static NSString *SwizLocStr(NSBundle *self, SEL _cmd, NSString *key, NSString *val, NSString *table) {
    if (gStringsOverlay && self == NSBundle.mainBundle && gStringsOverlay[key]) {
        return gStringsOverlay[key];
    }
    return origLocStr(self, _cmd, key, val, table);
}

// ---- BOSS 5: Virtual 1x vs 2x Backing Scale Override ----
static CGFloat gForcedScale = 0.0;
static CGFloat (*origWinScale)(id, SEL);
static CGFloat SwizWinScale(NSWindow *self, SEL _cmd) {
    return gForcedScale > 0 ? gForcedScale : origWinScale(self, _cmd);
}

// ---- BOSS 8b: Synthetic NSDraggingInfo for Drag & Drop into SwiftUI .onDrop! ----
@interface SRFakeDraggingInfo : NSObject <NSDraggingInfo>
@property (nonatomic, strong) NSWindow *draggingDestinationWindow;
@property (nonatomic) NSPoint draggingLocation;
@property (nonatomic, strong) NSPasteboard *draggingPasteboard;
@end
@implementation SRFakeDraggingInfo
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationCopy | NSDragOperationGeneric; }
- (NSPoint)draggedImageLocation { return self.draggingLocation; }
- (NSImage *)draggedImage { return nil; }
- (id)draggingSource { return nil; }
- (NSInteger)draggingSequenceNumber { return 1; }
- (void)slideDraggedImageTo:(NSPoint)screenPoint {}
- (void)enumerateDraggingItemsWithOptions:(NSDraggingItemEnumerationOptions)enumOpts forView:(NSView *)view classes:(NSArray<Class> *)classArray searchOptions:(NSDictionary<NSPasteboardReadingOptionKey,id> *)searchOptions usingBlock:(void (^)(NSDraggingItem *, NSInteger, BOOL *))block {}
@synthesize animatesToDestination, draggingFormation, numberOfValidItemsForDrop, springLoadingHighlight;
- (void)resetSpringLoading {}
@end

static BOOL CaptureWin(NSWindow *w, uint32_t opts, NSString *path) {
    LoadSL();
    uint32_t wid = (uint32_t)w.windowNumber;
    CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, opts);
    if (!imgs || CFArrayGetCount(imgs) == 0) return NO;
    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(d, img, NULL);
    BOOL ok = CGImageDestinationFinalize(d);
    CFRelease(d);
    fprintf(stderr, "[CAPTURE] %s -> %zux%zu (opts=0x%x)\n", path.lastPathComponent.UTF8String, CGImageGetWidth(img), CGImageGetHeight(img), opts);
    CFRelease(imgs);
    return ok;
}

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

// Find NSView that registered for drag types (SwiftUI .onDrop registers NSView drag types on NSHostingView!)
static NSView *FindDropTarget(NSView *v) {
    if (v.registeredDraggedTypes.count > 0) return v;
    for (NSView *s in v.subviews) { NSView *f = FindDropTarget(s); if (f) return f; }
    return nil;
}

static void (*origOrderBack)(id, SEL, id);
static void SwizOrder(NSWindow *self, SEL _cmd, id s) { origOrderBack(self, @selector(orderBack:), s); MoveToSpace(self); }
static BOOL RetYES(id s, SEL c) { return YES; }
static BOOL RetNO1(id s, SEL c, BOOL f) { return NO; }

__attribute__((constructor))
static void Init(void) {
    origLocStr = (void *)method_setImplementation(class_getInstanceMethod(NSBundle.class, @selector(localizedStringForKey:value:table:)), (IMP)SwizLocStr);
    origWinScale = (void *)method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(backingScaleFactor)), (IMP)SwizWinScale);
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
            NSString *outDir = @(getenv("SUPER_OUT_DIR") ?: "/tmp");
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

            // 1. Capture English 2x Retina + 1x non-Retina (kCGSWindowCaptureNominalResolution = 0x200)!
            CaptureWin(w, 0x0, [outDir stringByAppendingPathComponent:@"super-01-en-2x.png"]);
            CaptureWin(w, 0x200, [outDir stringByAppendingPathComponent:@"super-01-en-1x.png"]);

            // 2. Live AttributeGraph Re-Render Diff Profiler: dump AG BEFORE click -> click bumpBtn -> dump AG AFTER!
            void *ag = dlopen("/System/Library/PrivateFrameworks/AttributeGraph.framework/AttributeGraph", RTLD_NOW);
            void (*archiveJSON)(const char *) = dlsym(ag, "AGGraphArchiveJSON");
            archiveJSON([outDir stringByAppendingPathComponent:@"ag-before.json"].fileSystemRepresentation);

            id bumpBtn = FindByID(w.contentView, [NSMutableSet set], @"bumpBtn");
            [bumpBtn accessibilityPerformPress];
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
            archiveJSON([outDir stringByAppendingPathComponent:@"ag-after.json"].fileSystemRepresentation);

            // 3. BOSS 8b: Synthetic Drag & Drop into SwiftUI .onDrop!
            NSView *dropView = FindDropTarget(w.contentView);
            id dropZoneAX = FindByID(w.contentView, [NSMutableSet set], @"dropZone");
            NSRect dzScreen = [dropZoneAX accessibilityFrame];
            NSPoint dzWin = [w convertPointFromScreen:NSMakePoint(NSMidX(dzScreen), NSMidY(dzScreen))];
            fprintf(stderr, "[DRAGDROP] dropView=%s types=%lu dzWin=%s\n",
                    dropView ? class_getName(dropView.class) : "nil",
                    (unsigned long)dropView.registeredDraggedTypes.count,
                    NSStringFromPoint(dzWin).UTF8String);
            if (dropView) {
                NSPasteboard *dpb = [NSPasteboard pasteboardWithUniqueName];
                [dpb declareTypes:@[NSPasteboardTypeString] owner:nil];
                [dpb setString:@"Interstellar (2014).mkv" forType:NSPasteboardTypeString];
                SRFakeDraggingInfo *info = [SRFakeDraggingInfo new];
                info.draggingDestinationWindow = w;
                info.draggingLocation = dzWin;
                info.draggingPasteboard = dpb;
                NSDragOperation op = [dropView draggingEntered:info];
                BOOL prep = [dropView prepareForDragOperation:info];
                BOOL perf = [dropView performDragOperation:info];
                [dropView concludeDragOperation:info];
                fprintf(stderr, "[DRAGDROP] entered=0x%lx prepare=%d perform=%d\n", (unsigned long)op, prep, perf);
            }

            // 4. BOSS 6: LIVE Localization Hot-Switch English -> Czech WITHOUT restarting the app!
            gStringsOverlay = @{
                @"welcome_title": @"Ahoj z macOS!",
                @"welcome_subtitle": @"České texty přepnuté za běhu bez restartu",
                @"bump_button": @"Zvýšit"
            };
            InvalidateAG();
            [w.contentView setNeedsLayout:YES];
            [w.contentView setNeedsDisplay:YES];
            [w displayIfNeeded];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CaptureWin(w, 0x0, [outDir stringByAppendingPathComponent:@"super-02-cs-after-drop.png"]);
                fflush(stderr);
                exit(0);
            });
        });
    }];
    atexit_b(^{ if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace); });
}
