#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <mach-o/dyld.h>
#import <mach-o/getsect.h>
#import <os/lock.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

extern void *swift_allocObject(void *metadata, size_t requiredSize, size_t requiredAlignmentMask);
extern void swift_deallocObject(void *object, size_t allocatedSize, size_t allocatedAlignMask);
extern void swift_deallocClassInstance(void *object, size_t allocatedSize, size_t allocatedAlignMask);

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gMetaNames; // metadata ptr -> NSString name
static CFMutableDictionaryRef gCounts;    // metadata ptr -> NSInteger count

static void Bump(void *meta, int delta) {
    if (!meta || !gMetaNames) return;
    if (!CFDictionaryContainsKey(gMetaNames, meta)) return;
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

// Scan main binary's __TEXT,__swift5_types for every pure Swift class (kind == 16) and register its metadata pointer!
static void RegisterAppSwiftClasses(void) {
    const struct mach_header_64 *h = (const void *)_dyld_get_image_header(0);
    unsigned long sz = 0;
    const int32_t *entries = (const int32_t *)getsectiondata(h, "__TEXT", "__swift5_types", &sz);
    for (unsigned long i = 0; i < sz / 4; i++) {
        uintptr_t desc = (uintptr_t)&entries[i] + entries[i];
        uint32_t flags = *(const uint32_t *)desc;
        uint32_t kind = flags & 0x1F;
        const char *dbgName = (const char *)((desc + 8) + *(const int32_t *)(desc + 8));
        fprintf(stderr, "[SW5] i=%lu kind=%u flags=0x%x name=%s\n", i, kind, flags, dbgName ?: "?");
        if (kind != 16) continue;
        const char *name = (const char *)((desc + 8) + *(const int32_t *)(desc + 8));
        int32_t accRel = *(const int32_t *)(desc + 12);
        if (!accRel) continue;
        // Skip generic classes (bit 7 of flags)
        if (flags & 0x80) { fprintf(stderr, "  (generic, skipped)\n"); continue; }
        typedef struct { void *meta; size_t state; } MetaResp;
        MetaResp (*accessFn)(size_t) = (MetaResp (*)(size_t))((desc + 12) + accRel);
        void *meta = accessFn(0).meta;
        if (meta && name) {
            CFDictionarySetValue(gMetaNames, meta, (__bridge const void *)[@(name) copy]);
            fprintf(stderr, "[PURE-LEAK] Registered pure Swift class: %s (meta=%p)\n", name, meta);
        }
    }
}

static NSDictionary<NSString *, NSNumber *> *Snap(void) {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    os_unfair_lock_lock(&gLock);
    CFIndex n = CFDictionaryGetCount(gMetaNames);
    const void **k = calloc(n, sizeof(void *)), **v = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(gMetaNames, k, v);
    for (CFIndex i = 0; i < n; i++) {
        NSString *nm = (__bridge NSString *)v[i];
        NSInteger c = (NSInteger)CFDictionaryGetValue(gCounts, k[i]);
        out[nm] = @(c);
    }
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
    gMetaNames = CFDictionaryCreateMutable(NULL, 0, NULL, &kCFTypeDictionaryValueCallBacks);
    gCounts = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    RegisterAppSwiftClasses();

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
