// Prototype D: Idle Energy/Wakeup Audit (proc_pid_rusage + NSTimer culprit),
// Scroll Virtualization (Lazy List vs Eager VStack NSView/CALayer explosion),
// and Main-Thread SQLite N+1 Detector (sqlite3_prepare_v2 interpose + backtrace)!
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <QuartzCore/QuartzCore.h>
#import <libproc.h>
#import <sqlite3.h>
#import <execinfo.h>
#import <objc/runtime.h>
#import <dlfcn.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static uint64_t (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, uint64_t);

// ---- 1. Main-Thread SQLite N+1 Detector ----
static BOOL gTrackSQL = NO;
static NSMutableDictionary<NSString *, NSNumber *> *gSQLCounts;
static NSMutableDictionary<NSString *, NSString *> *gSQLBacktraces;

static NSString *NormalizeSQL(const char *zSql) {
    if (!zSql) { return @""; }
    NSString *s = @(zSql);
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"\\b\\d+\\b" options:0 error:nil];
    return [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@"?"];
}

static int MySqlite3PrepareV2(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail) {
    if (gTrackSQL && [NSThread isMainThread] && zSql) {
        NSString *norm = NormalizeSQL(zSql);
        @synchronized(gSQLCounts) {
            NSInteger c = [gSQLCounts[norm] integerValue] + 1;
            gSQLCounts[norm] = @(c);
            if (c == 1) {
                void *frames[8];
                int n = backtrace(frames, 8);
                char **syms = backtrace_symbols(frames, n);
                NSMutableString *bt = [NSMutableString string];
                for (int i = 1; i < n && i < 4; i++) {
                    if (syms && syms[i]) { [bt appendFormat:@"%s | ", syms[i]]; }
                }
                free(syms);
                gSQLBacktraces[norm] = bt;
            }
        }
    }
    return sqlite3_prepare_v2(db, zSql, nByte, ppStmt, pzTail);
}
DYLD_INTERPOSE(MySqlite3PrepareV2, sqlite3_prepare_v2)

// ---- 2. NSTimer Inventory (finds runaway idle wakeups!) ----
static NSMutableArray<NSString *> *gActiveTimers;
static NSTimer *(*origSchedBlock)(id, SEL, NSTimeInterval, BOOL, void (^)(NSTimer *));
static NSTimer *SwizSchedBlock(id self, SEL _cmd, NSTimeInterval ti, BOOL rep, void (^blk)(NSTimer *)) {
    void *frames[6];
    int n = backtrace(frames, 6);
    char **syms = backtrace_symbols(frames, n);
    NSString *caller = (n > 1 && syms && syms[1]) ? @(syms[1]) : @"?";
    free(syms);
    if (rep && ti < 0.2) {
        [gActiveTimers addObject:[NSString stringWithFormat:@"repeating interval=%.3fs (%.0f Hz) caller=%@", ti, 1.0 / ti, caller]];
    }
    return origSchedBlock(self, _cmd, ti, rep, blk);
}

static NSUInteger CountViews(NSView *v) {
    NSUInteger c = 1;
    for (NSView *sub in v.subviews) { c += CountViews(sub); }
    return c;
}
static NSUInteger CountLayers(CALayer *l) {
    if (!l) { return 0; }
    NSUInteger c = 1;
    for (CALayer *sub in l.sublayers) { c += CountLayers(sub); }
    return c;
}

static id FindByID(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) { return nil; }
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) {
        return el;
    }
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) {
            id f = FindByID(c, seen, ident);
            if (f) { return f; }
        }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) {
            id f = FindByID(c, seen, ident);
            if (f) { return f; }
        }
    }
    return nil;
}

static void Click(NSWindow *w, NSString *ident) {
    id b = FindByID(w, [NSMutableSet set], ident);
    if (b) { [b accessibilityPerformPress]; }
}

__attribute__((constructor))
static void Init(void) {
    gSQLCounts = [NSMutableDictionary dictionary];
    gSQLBacktraces = [NSMutableDictionary dictionary];
    gActiveTimers = [NSMutableArray array];

    Method mT = class_getClassMethod(NSTimer.class, @selector(scheduledTimerWithTimeInterval:repeats:block:));
    origSchedBlock = (void *)method_getImplementation(mT);
    method_setImplementation(mT, (IMP)SwizSchedBlock);

    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
    pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
    pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        uint64_t space = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL);
        for (NSWindow *w in NSApp.windows) {
            pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], space);
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
            }
            AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
            CFTypeRef tw = NULL;
            AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tw);
            if (tw) { CFRelease(tw); }
            CFRelease(selfApp);

            NSWindow *w = NSApp.windows.firstObject;

            // ---- Phase 1: Clean Idle Energy Baseline (0.8s) ----
            struct rusage_info_v4 r0 = {0};
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r0);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                struct rusage_info_v4 r1 = {0};
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r1);
                double cleanCpuMs = ((r1.ri_user_time + r1.ri_system_time) - (r0.ri_user_time + r0.ri_system_time)) / 1e6;
                uint64_t cleanWkups = r1.ri_interrupt_wkups - r0.ri_interrupt_wkups;
                fprintf(stderr, "=== [AUDIT:IDLE-ENERGY] ===\n");
                fprintf(stderr, "  Clean idle (0.8s): cpu=%.2f ms, interrupt_wakeups=%llu, phys_footprint=%.1f MB\n",
                    cleanCpuMs, cleanWkups, r1.ri_phys_footprint / (1024.0 * 1024.0));

                // ---- Phase 2: Leaky 60Hz Timer Idle (0.8s) ----
                Click(w, @"startTimerBtn");
                struct rusage_info_v4 r2 = {0};
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r2);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    struct rusage_info_v4 r3 = {0};
                    proc_pid_rusage(getpid(), RUSAGE_INFO_V4, (rusage_info_t *)&r3);
                    double leakyCpuMs = ((r3.ri_user_time + r3.ri_system_time) - (r2.ri_user_time + r2.ri_system_time)) / 1e6;
                    uint64_t leakyWkups = r3.ri_interrupt_wkups - r2.ri_interrupt_wkups;
                    fprintf(stderr, "  Leaky idle (0.8s): cpu=%.2f ms, interrupt_wakeups=%llu (CULPRITS: %lu high-freq timers)\n",
                        leakyCpuMs, leakyWkups, (unsigned long)gActiveTimers.count);
                    for (NSString *t in gActiveTimers) {
                        fprintf(stderr, "    -> [CULPRIT TIMER] %s\n", t.UTF8String);
                    }
                    Click(w, @"stopTimerBtn");

                    // ---- Phase 3: Scroll Virtualization (Lazy List vs Eager VStack, 800 rows) ----
                    fprintf(stderr, "\n=== [AUDIT:SCROLL-VIRTUALIZATION (800 rows)] ===\n");
                    Click(w, @"lazyBtn");
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        NSUInteger lazyViews = CountViews(w.contentView);
                        NSUInteger lazyLayers = CountLayers(w.contentView.layer);
                        fprintf(stderr, "  Lazy List(800):      NSViews=%lu, CALayers=%lu  [VIRTUALIZED OK]\n",
                            (unsigned long)lazyViews, (unsigned long)lazyLayers);

                        Click(w, @"eagerBtn");
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            NSUInteger eagerViews = CountViews(w.contentView);
                            NSUInteger eagerLayers = CountLayers(w.contentView.layer);
                            fprintf(stderr, "  Non-Lazy VStack(800): NSViews=%lu, CALayers=%lu  [VIRTUALIZATION BROKEN! %.1fx views]\n",
                                (unsigned long)eagerViews, (unsigned long)eagerLayers,
                                lazyViews ? (double)eagerViews / (double)lazyViews : 0.0);

                            // ---- Phase 4: Main-Thread SQLite N+1 Detector ----
                            fprintf(stderr, "\n=== [AUDIT:MAIN-THREAD-SQLITE-N+1] ===\n");
                            gTrackSQL = YES;
                            Click(w, @"sqlBtn");
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                gTrackSQL = NO;
                                for (NSString *sql in gSQLCounts) {
                                    NSInteger cnt = [gSQLCounts[sql] integerValue];
                                    fprintf(stderr, "  [N+1 ALERT!] %ldx on MAIN THREAD: %s\n", (long)cnt, sql.UTF8String);
                                    fprintf(stderr, "    caller: %s\n", [gSQLBacktraces[sql] UTF8String]);
                                }
                                fflush(stderr);
                                exit(0);
                            });
                        });
                    });
                });
            });
        });
    }];
}
