#import <AppKit/AppKit.h>
#include <dlfcn.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

extern const void *swift_getWitnessTable(const void *conformance, const void *type, const void *arguments);
static int gCalls = 0;

static const void *MyGetWT(const void *conformance, const void *type, const void *arguments) {
    const void *wt = swift_getWitnessTable(conformance, type, arguments);
    if (gCalls < 20) {
        gCalls++;
        Dl_info ic = {0}, it = {0};
        dladdr(conformance, &ic);
        dladdr(type, &it);
        fprintf(stderr, "[WT#%d] wt=%p conf=%s type=%s\n", gCalls, wt, ic.dli_sname ?: "?", it.dli_sname ?: "?");
        if (wt) {
            const void *const *slots = (const void *const *)wt;
            for (int i = 0; i < 6; i++) {
                Dl_info is = {0};
                if (slots[i]) dladdr(slots[i], &is);
                if (is.dli_sname && strstr(is.dli_sname, "Stock")) {
                    fprintf(stderr, "   slot[%d] = %p (%s)\n", i, slots[i], is.dli_sname);
                }
            }
        }
        fflush(stderr);
    }
    return wt;
}
DYLD_INTERPOSE(MyGetWT, swift_getWitnessTable)

__attribute__((constructor))
static void Init(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory]; });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) { [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1]; [w orderBack:nil]; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ exit(0); });
    }];
}
