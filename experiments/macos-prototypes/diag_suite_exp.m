#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <malloc/malloc.h>
#import <mach/mach.h>
#import <execinfo.h>
#import <dlfcn.h>
#import <pthread.h>
#import <mach-o/dyld.h>

// ---- 1. Malloc Zone Live Instance Counter for App Classes (Opus #16 & Astra #19!) ----
typedef struct {
    CFMutableSetRef appClasses;
    CFMutableDictionaryRef counts;
} ZoneScanCtx;

static kern_return_t MemReader(task_t task, vm_address_t addr, vm_size_t size, void **out) {
    *out = (void *)addr;
    return KERN_SUCCESS;
}

static void ZoneCallback(task_t task, void *ctxPtr, unsigned type, vm_range_t *ranges, unsigned count) {
    ZoneScanCtx *ctx = (ZoneScanCtx *)ctxPtr;
    for (unsigned i = 0; i < count; i++) {
        if (ranges[i].size < sizeof(void *)) continue;
        uintptr_t rawIsa = *(uintptr_t *)ranges[i].address;
        // Strip ARM64 non-pointer isa mask
        Class cls = (__bridge Class)(void *)(rawIsa & 0x00007ffffffffff8ULL);
        if (cls && (CFSetContainsValue(ctx->appClasses, (__bridge const void *)cls) || CFSetContainsValue(ctx->appClasses, (const void *)rawIsa))) { Class hit = CFSetContainsValue(ctx->appClasses, (__bridge const void *)cls) ? cls : (__bridge Class)(void *)rawIsa; NSInteger cur = (NSInteger)CFDictionaryGetValue(ctx->counts, (__bridge const void *)hit); CFDictionarySetValue(ctx->counts, (__bridge const void *)hit, (const void *)(cur + 1)); } if (0 && CFSetContainsValue(ctx->appClasses, (__bridge const void *)cls)) {
            NSInteger cur = (NSInteger)CFDictionaryGetValue(ctx->counts, (__bridge const void *)cls);
            CFDictionarySetValue(ctx->counts, (__bridge const void *)cls, (const void *)(cur + 1));
        }
    }
}

static NSDictionary<NSString *, NSNumber *> *CountAppInstances(void) {
    const char *mainPath = _dyld_get_image_name(0);
    unsigned int numClasses = 0;
    Class *all = objc_copyClassList(&numClasses);
    CFMutableSetRef appClasses = CFSetCreateMutable(NULL, 0, NULL);
    for (unsigned int i = 0; i < numClasses; i++) {
        const char *img = class_getImageName(all[i]);
        if (img && mainPath && strcmp(img, mainPath) == 0) {
            CFSetAddValue(appClasses, (__bridge const void *)all[i]);
        }
    }
    free(all);

    CFMutableDictionaryRef counts = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
    ZoneScanCtx ctx = { .appClasses = appClasses, .counts = counts };
    vm_address_t *zones = NULL;
    unsigned zoneCount = 0;
    if (malloc_get_all_zones(mach_task_self(), MemReader, &zones, &zoneCount) == KERN_SUCCESS) {
        for (unsigned z = 0; z < zoneCount; z++) {
            malloc_zone_t *zone = (malloc_zone_t *)zones[z];
            if (zone && zone->introspect && zone->introspect->enumerator) {
                zone->introspect->enumerator(mach_task_self(), &ctx, MALLOC_PTR_IN_USE_RANGE_TYPE, (vm_address_t)zone, MemReader, ZoneCallback);
            }
        }
    }
    NSMutableDictionary<NSString *, NSNumber *> *res = [NSMutableDictionary dictionary];
    CFIndex n = CFDictionaryGetCount(counts);
    const void **keys = calloc(n, sizeof(void *));
    const void **vals = calloc(n, sizeof(void *));
    CFDictionaryGetKeysAndValues(counts, keys, vals);
    for (CFIndex i = 0; i < n; i++) {
        res[@(class_getName((__bridge Class)keys[i]))] = @((NSInteger)vals[i]);
    }
    free(keys); free(vals);
    CFRelease(counts); CFRelease(appClasses);
    return res;
}

// ---- 2. Main-Thread Hitch Watchdog (samples main thread mach state when ping > 50ms!) ----
static mach_port_t gMainThreadPort;
static volatile BOOL gPong = YES;
static volatile BOOL gStopWatchdog = NO;
static NSString *gCurrentAction = @"idle";

static void StartWatchdog(void) {
    gMainThreadPort = mach_thread_self();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        while (!gStopWatchdog) {
            gPong = NO;
            CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
            dispatch_async(dispatch_get_main_queue(), ^{ gPong = YES; });
            usleep(60000); // 60ms threshold
            if (!gPong && !gStopWatchdog) {
                // Suspend main thread briefly & read PC/FP!
                thread_suspend(gMainThreadPort);
                arm_thread_state64_t state;
                mach_msg_type_number_t count = ARM_THREAD_STATE64_COUNT;
                kern_return_t kr = thread_get_state(gMainThreadPort, ARM_THREAD_STATE64, (thread_state_t)&state, &count);
                thread_resume(gMainThreadPort);
                while (!gPong && !gStopWatchdog) usleep(10000);
                double durMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
                Dl_info info = {0};
                uintptr_t pc = kr == KERN_SUCCESS ? (uintptr_t)__darwin_arm_thread_state64_get_pc(state) : 0;
                dladdr((void *)pc, &info);
                fprintf(stderr, "[HITCH-WATCHDOG] Main thread blocked %.0fms during action=\"%s\" | sampled PC=%s (%s)\n",
                        durMs, gCurrentAction.UTF8String, info.dli_sname ?: "?", info.dli_fname ?: "?");
                fflush(stderr);
            }
        }
    });
}

// ---- 3. Responder Chain & Menu Item Explainer (Astra #6!) ----
static void ExplainMenuItem(NSString *title) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        for (NSMenuItem *item in top.submenu.itemArray) {
            if ([item.title containsString:title]) {
                [top.submenu update];
                id target = [NSApp targetForAction:item.action to:item.target from:item];
                NSMutableArray *chain = [NSMutableArray array];
                NSResponder *r = NSApp.windows.firstObject.firstResponder;
                while (r) {
                    [chain addObject:NSStringFromClass(r.class)];
                    r = r.nextResponder;
                }
                [chain addObject:NSStringFromClass(NSApp.class)];
                fprintf(stderr, "[MENU-EXPLAIN] \"%s\" -> enabled=%d action=%s target=%s\n  Responder chain: %s\n",
                        item.title.UTF8String, item.isEnabled,
                        item.action ? sel_getName(item.action) : "(none)",
                        target ? NSStringFromClass([target class]).UTF8String : "(nil — NO RESPONDER)",
                        [chain componentsJoinedByString:@" -> "].UTF8String);
                fflush(stderr);
                return;
            }
        }
    }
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
static void DiagInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) { [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1]; [w orderBack:nil]; }
        StartWatchdog();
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

            // 1. Leak detection across 5 cycles!
            id cycleBtn = FindByID(w.contentView, [NSMutableSet set], @"cycleBtn");
            [cycleBtn accessibilityPerformPress]; // warm-up 1 cycle
            NSDictionary<NSString *, NSNumber *> *before = CountAppInstances();
            for (int i = 0; i < 5; i++) {
                @autoreleasepool { [cycleBtn accessibilityPerformPress]; }
            }
            NSDictionary<NSString *, NSNumber *> *after = CountAppInstances();
            fprintf(stderr, "=== LEAK DETECTOR (after 5x Cycle Sheet) ===\n");
            for (NSString *cls in after) {
                NSInteger d = after[cls].integerValue - before[cls].integerValue;
                if (d != 0) {
                    fprintf(stderr, "  [LEAK SUSPECT] %s: %ld -> %ld (delta +%ld for 5 cycles!)\n",
                            cls.UTF8String, (long)before[cls].integerValue, (long)after[cls].integerValue, (long)d);
                } else {
                    fprintf(stderr, "  [CLEAN]        %s: %ld -> %ld (delta 0)\n",
                            cls.UTF8String, (long)before[cls].integerValue, (long)after[cls].integerValue);
                }
            }

            // 2. Main-thread hitch detection!
            gCurrentAction = @"click(#hitchBtn)";
            id hitchBtn = FindByID(w.contentView, [NSMutableSet set], @"hitchBtn");
            [hitchBtn accessibilityPerformPress];
            gCurrentAction = @"idle";

            // 3. Menu / Responder Chain explainer!
            ExplainMenuItem(@"Save Document");

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                gStopWatchdog = YES;
                fflush(stderr);
                exit(0);
            });
        });
    }];
}
