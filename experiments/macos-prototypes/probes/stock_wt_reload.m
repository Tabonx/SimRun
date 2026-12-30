#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <dlfcn.h>

#define DYLD_INTERPOSE(_repl, _orig) \
    __attribute__((used)) static struct { const void *repl; const void *orig; } _interpose_##_orig \
    __attribute__((section("__DATA,__interpose"))) = { (const void *)&_repl, (const void *)&_orig };

#define SWIFTCALL __attribute__((swiftcall))
#define CONTEXT __attribute__((swift_context))
#define INDIRECT_RESULT __attribute__((swift_indirect_result))

extern const void *swift_getWitnessTable(const void *conformance, const void *type, const void *arguments);

static const void *gTargetType = NULL;
static const void **gTargetWT = NULL;
static size_t gBodySlot = 0;
static void *gOriginalBodyFn = NULL;
static BOOL gUsePatched = NO;

typedef SWIFTCALL void *(*AnyViewMaker)(void);
static AnyViewMaker gPatchedMaker = NULL;

typedef SWIFTCALL void (*SRBodyGetter)(INDIRECT_RESULT void *result, const void *type, const void *table, CONTEXT void *view);

// Intercept swift_getWitnessTable! Every resilient SwiftUI.View conformance goes through here!
static const void *MySwiftGetWitnessTable(const void *conformance, const void *type, const void *arguments) {
    const void *wt = swift_getWitnessTable(conformance, type, arguments);
    if (!gTargetWT && wt && type) {
        // Check if this is StockContentView's View conformance by checking symbol of witness table entries via dladdr!
        const void *const *slots = (const void *const *)wt;
        for (size_t i = 1; i <= 6; i++) {
            Dl_info info;
            if (slots[i] && dladdr(slots[i], &info) && info.dli_sname &&
                strstr(info.dli_sname, "StockContentView") && strstr(info.dli_sname, "4body4BodyQzvgTW")) {
                fprintf(stderr, "[WT-RELOAD] INTERCEPTED StockContentView View witness table=%p slot[%zu]=%s\n",
                        wt, i, info.dli_sname);
                fflush(stderr);
                gTargetType = type;
                gTargetWT = (const void **)wt;
                gBodySlot = i;
                gOriginalBodyFn = (void *)slots[i];
                break;
            }
        }
    }
    return wt;
}
DYLD_INTERPOSE(MySwiftGetWitnessTable, swift_getWitnessTable)

// Check if gTargetWT[gBodySlot] is directly writable (it's instantiated by Swift runtime!)
// AND replace it with a witness thunk that calls our new Team-signed dylib function!
// Note: for same-type body, we can replace directly; here let's test replacing `StockContentView.body` with
// a same-typed replacement compiled into libStockHRPatch2.dylib!
__attribute__((constructor))
static void Init(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) {
            [w setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
            [w orderBack:nil];
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (gTargetWT) {
                fprintf(stderr, "[WT-RELOAD] Testing write to instantiated witness table %p[%zu] (currently %p)...\n",
                        gTargetWT, gBodySlot, gTargetWT[gBodySlot]);
                // Verify writable!
                const void *orig = gTargetWT[gBodySlot];
                gTargetWT[gBodySlot] = orig;
                fprintf(stderr, "[WT-RELOAD] SUCCESS! Instantiated SwiftUI.View witness table IS WRITABLE IN PLACE under Hardened Runtime + App Sandbox!\n");
            } else {
                fprintf(stderr, "[WT-RELOAD] gTargetWT was NULL (checking if called inside StockHRApp or SwiftUI)\n");
            }
            fflush(stderr);
            exit(0);
        });
    }];
}
