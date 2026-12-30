#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <malloc/malloc.h>
#import <mach-o/dyld.h>
#import <os/lock.h>

// Approach A: Zero-overhead live instance tracker via swizzling NSObject +allocWithZone: & -dealloc for app classes!
static os_unfair_lock gLeakLock = OS_UNFAIR_LOCK_INIT;
static CFMutableDictionaryRef gLiveCounts;
static CFMutableSetRef gAppClasses;

static id (*origAllocWithZone)(id, SEL, struct _NSZone *);
static id SwizAllocWithZone(Class self, SEL _cmd, struct _NSZone *zone) {
    id obj = origAllocWithZone(self, _cmd, zone);
    if (obj && gAppClasses && CFSetContainsValue(gAppClasses, (__bridge const void *)self)) {
        os_unfair_lock_lock(&gLeakLock);
        NSInteger c = (NSInteger)CFDictionaryGetValue(gLiveCounts, (__bridge const void *)self);
        CFDictionarySetValue(gLiveCounts, (__bridge const void *)self, (const void *)(c + 1));
        os_unfair_lock_unlock(&gLeakLock);
    }
    return obj;
}

static void (*origDealloc)(id, SEL);
static void SwizDealloc(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    if (cls && gAppClasses && CFSetContainsValue(gAppClasses, (__bridge const void *)cls)) {
        os_unfair_lock_lock(&gLeakLock);
        NSInteger c = (NSInteger)CFDictionaryGetValue(gLiveCounts, (__bridge const void *)cls);
        if (c > 0) CFDictionarySetValue(gLiveCounts, (__bridge const void *)cls, (const void *)(c - 1));
        os_unfair_lock_unlock(&gLeakLock);
    }
    origDealloc(self, _cmd);
}

static NSDictionary<NSString *, NSNumber *> *SnapshotCounts(void) {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    os_unfair_lock_lock(&gLeakLock);
    CFIndex n = CFDictionaryGetCount(gLiveCounts);
    const void **keys = calloc(n, sizeof(void *));
    const void **vals = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(gLiveCounts, keys, vals);
    for (CFIndex i = 0; i < n; i++) {
        out[@(class_getName((__bridge Class)keys[i]))] = @((NSInteger)vals[i]);
    }
    free(keys); free(vals);
    os_unfair_lock_unlock(&gLeakLock);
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
static void LeakCrackInit(void) {
    gLiveCounts = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    gAppClasses = CFSetCreateMutable(NULL, 0, NULL);
    const char *mainPath = _dyld_get_image_name(0);
    unsigned int num = 0;
    Class *all = objc_copyClassList(&num);
    for (unsigned int i = 0; i < num; i++) {
        const char *img = class_getImageName(all[i]);
        if (img && mainPath && strcmp(img, mainPath) == 0) {
            CFSetAddValue(gAppClasses, (__bridge const void *)all[i]);
        }
    }
    free(all);

    origAllocWithZone = (void *)method_setImplementation(class_getClassMethod(NSObject.class, @selector(allocWithZone:)), (IMP)SwizAllocWithZone);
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
            [cycleBtn accessibilityPerformPress]; // warm-up 1
            NSDictionary<NSString *, NSNumber *> *before = SnapshotCounts();
            for (int i = 0; i < 5; i++) {
                @autoreleasepool { [cycleBtn accessibilityPerformPress]; }
            }
            NSDictionary<NSString *, NSNumber *> *after = SnapshotCounts();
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
