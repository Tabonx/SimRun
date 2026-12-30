#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <os/lock.h>
#include <dlfcn.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

extern id objc_allocWithZone(Class cls);
extern id objc_alloc(Class cls);
extern void *swift_allocObject(void *metadata, size_t requiredSize, size_t requiredAlignmentMask);

static os_unfair_lock gLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gCounts;
static const char *gMainPath;

static void BumpClass(Class cls, int delta) {
    if (!cls || !gMainPath || !gCounts) return;
    const char *nm = class_getName(cls);
    if (!nm || strstr(nm, "DiagApp") == NULL) return;
    os_unfair_lock_lock(&gLock);
    NSInteger c = (NSInteger)CFDictionaryGetValue(gCounts, (__bridge const void *)cls);
    CFDictionarySetValue(gCounts, (__bridge const void *)cls, (const void *)(c + delta));
    os_unfair_lock_unlock(&gLock);
}

static id MyObjcAllocWithZone(Class cls) {
    id obj = objc_allocWithZone(cls);
    BumpClass(cls, +1);
    return obj;
}
DYLD_INTERPOSE(MyObjcAllocWithZone, objc_allocWithZone)
static id MyObjcAlloc(Class cls) { id obj = objc_alloc(cls); BumpClass(cls, +1); return obj; }
DYLD_INTERPOSE(MyObjcAlloc, objc_alloc)

static void *MySwiftAllocObject(void *metadata, size_t sz, size_t align) {
    void *obj = swift_allocObject(metadata, sz, align);
    BumpClass((__bridge Class)metadata, +1);
    return obj;
}
// swift_allocObject skipped (non-ObjC metadata)

static void (*origDealloc)(id, SEL);
static void SwizDealloc(id self, SEL _cmd) {
    BumpClass(object_getClass(self), -1);
    origDealloc(self, _cmd);
}

static NSDictionary<NSString *, NSNumber *> *Snap(void) {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    os_unfair_lock_lock(&gLock);
    CFIndex n = CFDictionaryGetCount(gCounts);
    const void **k = calloc(n, sizeof(void *)), **v = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(gCounts, k, v);
    for (CFIndex i = 0; i < n; i++) out[@(class_getName((__bridge Class)k[i]))] = @((NSInteger)v[i]);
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
    gCounts = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    gMainPath = _dyld_get_image_name(0);
    origDealloc = (void *)method_setImplementation(class_getInstanceMethod(NSObject.class, NSSelectorFromString(@"dealloc")), (IMP)SwizDealloc);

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
            id cycleBtn = FindByID(w.contentView, [NSMutableSet set], @"cycleBtn");
            [cycleBtn accessibilityPerformPress]; [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]; // warm-up
            NSDictionary<NSString *, NSNumber *> *before = Snap();
            for (int i = 0; i < 5; i++) {
                @autoreleasepool { [cycleBtn accessibilityPerformPress]; }
                [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
            }
            NSDictionary<NSString *, NSNumber *> *after = Snap();
            fprintf(stderr, "=== ACTION-BLAMED LEAK DETECTOR (5x click #cycleBtn) ===\n");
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
