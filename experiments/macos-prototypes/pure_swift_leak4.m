#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <mach-o/dyld.h>
#import <os/lock.h>
#import <dlfcn.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

extern void *swift_allocObject(void *metadata, size_t requiredSize, size_t requiredAlignmentMask);
extern void swift_deallocObject(void *object, size_t allocatedSize, size_t allocatedAlignMask);
extern void swift_deallocClassInstance(void *object, size_t allocatedSize, size_t allocatedAlignMask);

typedef struct { const char *data; size_t length; } TypeNamePair;
extern TypeNamePair swift_getTypeName(void *metadata, bool qualified);

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gCounts;
static CFMutableDictionaryRef gChecked; // meta -> (const void *)(1 if app class, 2 if ignored)
static char gModulePrefix[128];

static BOOL IsTrackedClass(void *meta) {
    if (!meta || !gChecked || !gModulePrefix[0]) return NO;
    os_unfair_lock_lock(&gLock);
    uintptr_t cached = (uintptr_t)CFDictionaryGetValue(gChecked, meta);
    os_unfair_lock_unlock(&gLock);
    if (cached) return cached == 1;

    // Swift class metadata has kind == 0 OR isa pointer > 0x7FF (whereas HeapLocalVariable=0x400, Box=0x401, etc. have kind <= 0x7FF!)
    uintptr_t kind = *(const uintptr_t *)meta;
    BOOL match = NO;
    if (kind == 0 || kind > 0x7FF) {
        TypeNamePair tn = swift_getTypeName(meta, true);
        static int seenDbg = 0; if (tn.data && seenDbg < 8 && strstr(tn.data, "Pure")) { seenDbg++; fprintf(stderr, "[DBG-TYPE] %.*s\n", (int)tn.length, tn.data); }
        if (tn.data && strstr(tn.data, "PureSwiftLeakApp") != NULL) {
            match = YES;
        }
    }
    os_unfair_lock_lock(&gLock);
    CFDictionarySetValue(gChecked, meta, (const void *)(match ? 1 : 2));
    os_unfair_lock_unlock(&gLock);
    return match;
}

static void Bump(void *meta, int delta) {
    if (!gCounts || !IsTrackedClass(meta)) return;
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

static NSDictionary<NSString *, NSNumber *> *Snap(void) {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    os_unfair_lock_lock(&gLock);
    CFIndex n = CFDictionaryGetCount(gCounts);
    const void **k = calloc(n, sizeof(void *)), **v = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(gCounts, k, v);
    for (CFIndex i = 0; i < n; i++) {
        TypeNamePair tn = swift_getTypeName((void *)k[i], true);
        NSString *nm = [[NSString alloc] initWithBytes:tn.data length:tn.length encoding:NSUTF8StringEncoding];
        out[nm] = @((NSInteger)v[i]);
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
    const char *exec = strrchr(_dyld_get_image_name(0), '/');
    snprintf(gModulePrefix, sizeof gModulePrefix, "%s.", exec ? exec + 1 : "");
    gCounts = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    gChecked = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);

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
            id btn = FindByID(w.contentView, [NSMutableSet set], @"pureCycleBtn"); fprintf(stderr, "[PURE-LEAK] btn=%p gModulePrefix=%s\n", btn, gModulePrefix);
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
