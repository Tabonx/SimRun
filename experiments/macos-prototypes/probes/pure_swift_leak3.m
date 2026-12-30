#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <os/lock.h>
#import <dlfcn.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

extern void *swift_allocObject(void *metadata, size_t requiredSize, size_t requiredAlignmentMask);
extern void swift_deallocObject(void *object, size_t allocatedSize, size_t allocatedAlignMask);
extern void swift_deallocClassInstance(void *object, size_t allocatedSize, size_t allocatedAlignMask);
extern void swift_deallocPartialClassInstance(void *object, void *metadata, size_t allocatedSize, size_t allocatedAlignMask);

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gCounts;
static uintptr_t gMainStart = 0, gMainEnd = 0;

static void ComputeMainRange(void) {
    const struct mach_header_64 *h = (const void *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    uintptr_t lo = UINTPTR_MAX, hi = 0;
    const struct load_command *c = (const void *)(h + 1);
    for (uint32_t k = 0; k < h->ncmds; k++, c = (const void *)((const char *)c + c->cmdsize)) {
        if (c->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const void *)c;
            if (strcmp(seg->segname, "__PAGEZERO") == 0) continue;
            uintptr_t s = seg->vmaddr + slide, e = s + seg->vmsize;
            if (s < lo) lo = s;
            if (e > hi) hi = e;
        }
    }
    gMainStart = lo; gMainEnd = hi;
}

static BOOL IsAppMetadata(void *meta) {
    uintptr_t p = (uintptr_t)meta;
    return p >= gMainStart && p < gMainEnd;
}

static void Bump(void *meta, int delta) {
    if (!gCounts || !IsAppMetadata(meta)) return;
    os_unfair_lock_lock(&gLock);
    NSInteger c = (NSInteger)CFDictionaryGetValue(gCounts, meta);
    CFDictionarySetValue(gCounts, meta, (const void *)(c + delta));
    os_unfair_lock_unlock(&gLock);
}

static void *MySwiftAllocObject(void *metadata, size_t sz, size_t align) {
    void *obj = swift_allocObject(metadata, sz, align);
    Bump(metadata, +1);
    return obj;
}
DYLD_INTERPOSE(MySwiftAllocObject, swift_allocObject)

static void MySwiftDeallocObject(void *obj, size_t sz, size_t align) {
    if (obj) Bump(*(void **)obj, -1);
    swift_deallocObject(obj, sz, align);
}
DYLD_INTERPOSE(MySwiftDeallocObject, swift_deallocObject)

static void MySwiftDeallocClassInstance(void *obj, size_t sz, size_t align) {
    if (obj) Bump(*(void **)obj, -1);
    swift_deallocClassInstance(obj, sz, align);
}
DYLD_INTERPOSE(MySwiftDeallocClassInstance, swift_deallocClassInstance)

static NSString *NameOfMeta(void *meta) {
    // Swift ClassMetadata has ContextDescriptor* at offset 8*8 = 64 bytes on arm64 (or use swift_getTypeName!)
    typedef struct { const char *data; size_t length; } TypeNamePair;
    static TypeNamePair (*getTypeName)(void *meta, bool qualified);
    if (!getTypeName) getTypeName = dlsym(RTLD_DEFAULT, "swift_getTypeName");
    if (getTypeName) {
        TypeNamePair pair = getTypeName(meta, true);
        if (pair.data && pair.length > 0 && pair.length < 256) {
            return [[NSString alloc] initWithBytes:pair.data length:pair.length encoding:NSUTF8StringEncoding];
        }
    }
    return [NSString stringWithFormat:@"meta@%p", meta];
}

static NSDictionary<NSString *, NSNumber *> *Snap(void) {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    os_unfair_lock_lock(&gLock);
    CFIndex n = CFDictionaryGetCount(gCounts);
    const void **k = calloc(n, sizeof(void *)), **v = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(gCounts, k, v);
    for (CFIndex i = 0; i < n; i++) out[NameOfMeta((void *)k[i])] = @((NSInteger)v[i]);
    free(k); free(v);
    os_unfair_lock_unlock(&gLock);
    return out;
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

__attribute__((constructor))
static void Init(void) {
    ComputeMainRange();
    gCounts = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) { [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1]; [w orderBack:nil]; }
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
            for (NSWindow *win in NSApp.windows) { if (win.isVisible && win.frame.size.width > 100) { w = win; break; } }
            id btn = FindByID(w.contentView, [NSMutableSet set], @"pureCycleBtn");
            [btn accessibilityPerformPress];
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            NSDictionary<NSString *, NSNumber *> *before = Snap();
            for (int i = 0; i < 5; i++) {
                [btn accessibilityPerformPress];
                [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
            }
            NSDictionary<NSString *, NSNumber *> *after = Snap();
            fprintf(stderr, "=== PURE SWIFT @Observable LEAK DETECTOR (5x click #pureCycleBtn) ===\n");
            for (NSString *cls in after) {
                NSInteger b = before[cls].integerValue, a = after[cls].integerValue, d = a - b;
                fprintf(stderr, "  [%s] %s: %ld -> %ld (delta %+ld)\n",
                        d >= 5 ? "LEAK!" : "CLEAN", cls.UTF8String, (long)b, (long)a, (long)d);
            }
            fflush(stderr);
            exit(0);
        });
    }];
}
