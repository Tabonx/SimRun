#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <os/lock.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

extern void *swift_allocObject(void *metadata, size_t requiredSize, size_t requiredAlignmentMask);
extern void swift_deallocObject(void *object, size_t allocatedSize, size_t allocatedAlignMask);
extern void swift_deallocClassInstance(void *object, size_t allocatedSize, size_t allocatedAlignMask);

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gMetaNames;
static CFMutableDictionaryRef gCounts;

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

#include <mach-o/nlist.h>
#import <objc/runtime.h>
static void RegisterAppSwiftClasses(void) {
    // Register every pure Swift class from the app module via objc_copyClassList (on Apple platforms Swift classes are valid Class metadata pointers!)
    NSString *execName = [[@( _dyld_get_image_name(0) ) lastPathComponent] copy];
    NSString *prefix = [execName stringByAppendingString:@"."];
    unsigned int num = 0;
    Class *all = objc_copyClassList(&num);
    for (unsigned int i = 0; i < num; i++) {
        const char *nm = class_getName(all[i]);
        if (nm && strstr(nm, execName.UTF8String) && !CFDictionaryContainsKey(gMetaNames, (__bridge const void *)all[i])) {
            void *meta = (__bridge void *)all[i];
            CFDictionarySetValue(gMetaNames, meta, (__bridge const void *)[@(nm) copy]);
            fprintf(stderr, "[PURE-LEAK] Registered pure Swift class: %s (meta=%p)\n", nm, meta);
        }
    }
    free(all);
}

static NSDictionary<NSString *, NSNumber *> *Snap(void) {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    os_unfair_lock_lock(&gLock);
    CFIndex n = CFDictionaryGetCount(gMetaNames);
    const void **k = calloc(n, sizeof(void *)), **v = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(gMetaNames, k, v);
    for (CFIndex i = 0; i < n; i++) out[(__bridge NSString *)v[i]] = @((NSInteger)CFDictionaryGetValue(gCounts, k[i]));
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
            RegisterAppSwiftClasses();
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
