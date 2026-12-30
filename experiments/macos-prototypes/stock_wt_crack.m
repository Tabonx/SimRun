#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <mach-o/getsect.h>
#import <dlfcn.h>
#include <sys/stat.h>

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

static void InvalidateAG(void) {
    uintptr_t graphs = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph11_all_graphsE");
    uintptr_t lock = PrivateSymbol("AttributeGraph", "__ZN2AG5Graph16_all_graphs_lockE");
    void (*markAll)(void *) = (void (*)(void *))PrivateSymbol("AttributeGraph", "__ZN2AG5Graph14value_mark_allEv");
    if (!graphs || !lock || !markAll) return;
    os_unfair_lock_lock((os_unfair_lock_t)lock);
    for (void *g = *(void **)graphs; g; g = *(void **)g) markAll(g);
    os_unfair_lock_unlock((os_unfair_lock_t)lock);
}

static void CaptureFD(NSWindow *w, int fd) {
    LoadSL();
    uint32_t wid = (uint32_t)w.windowNumber;
    CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
    if (!imgs || CFArrayGetCount(imgs) == 0) return;
    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef d = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(d, img, NULL);
    CGImageDestinationFinalize(d);
    CFRelease(d);
    CFRelease(imgs);
    write(fd, data.bytes, data.length);
}

// Find StockContentView's SwiftUI.View conformance in main binary's __TEXT,__swift5_proto and call swift_getWitnessTable!
static const void **FindStockContentViewWT(int *outBodySlot) {
    const void *(*getWT)(const void *, const void *, const void *) = dlsym(RTLD_DEFAULT, "swift_getWitnessTable");
    uintptr_t conf = PrivateSymbol("StockHRApp", "_$s10StockHRApp0A11ContentViewV7SwiftUI0D0AAMc");
    uintptr_t meta = PrivateSymbol("StockHRApp", "_$s10StockHRApp0A11ContentViewVN");
    fprintf(stderr, "[STOCK-WT] sym lookup: conf=0x%lx meta=0x%lx\n", (unsigned long)conf, (unsigned long)meta);
    if (!conf || !meta) return NULL;
    const void *wt = getWT((const void *)conf, (const void *)meta, NULL);
    fprintf(stderr, "[STOCK-WT] swift_getWitnessTable -> wt=%p\n", wt);
    const void *const *slots = (const void *const *)wt;
    for (int s = 1; s <= 6; s++) {
        Dl_info info = {0};
        if (slots[s] && dladdr(slots[s], &info) && info.dli_sname) {
            fprintf(stderr, "   slot[%d] = %p (%s)\n", s, slots[s], info.dli_sname);
            if (strstr(info.dli_sname, "4body4BodyQzvgTW")) *outBodySlot = s;
        }
    }
    return (const void **)wt;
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
static void Init(void) {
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
            NSWindow *w = nil;
            for (NSWindow *win in NSApp.windows) { if (win.isVisible && win.frame.size.width > 200) { w = win; break; } }
            CaptureFD(w, 3);

            // Read Team-signed patch dylib bytes from inherited fd 5 and write inside sandbox tmp!
            NSString *patchPath = @(getenv("PATCH_DYLIB_PATH") ?: "/tmp/simrun_stock_patch.dylib");
            void *h = dlopen(patchPath.fileSystemRepresentation, RTLD_NOW);
            if (!h) fprintf(stderr, "[STOCK-WT] dlerror: %s\n", dlerror());
            const void *(*getNewWT)(void) = h ? dlsym(h, "get_new_stock_view_wt") : NULL;
            const void *const *newWT = getNewWT ? getNewWT() : NULL;
            fprintf(stderr, "[STOCK-WT] dlopen(%s) -> %p newWT=%p\n",
                    patchPath.UTF8String, h, newWT);

            int bodySlot = -1;
            const void **oldWT = FindStockContentViewWT(&bodySlot);
            if (oldWT && newWT && bodySlot > 0) {
                fprintf(stderr, "[STOCK-WT] Swapping oldWT[%d]=%p -> newWT[%d]=%p (NO -enable-implicit-dynamic, NO __TEXT write!)\n",
                        bodySlot, oldWT[bodySlot], bodySlot, newWT[bodySlot]);
                oldWT[bodySlot] = newWT[bodySlot];
                InvalidateAG();
                [w.contentView setNeedsLayout:YES];
                [w.contentView setNeedsDisplay:YES];
                [w displayIfNeeded];
            }
            fflush(stderr);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                CaptureFD(w, 4);
                exit(0);
            });
        });
    }];
    atexit_b(^{ if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace); });
}
