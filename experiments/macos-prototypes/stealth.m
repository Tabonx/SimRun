#import <AppKit/AppKit.h>
#import <objc/runtime.h>

static void (*origMakeKeyAndOrderFront)(id, SEL, id);
static void (*origOrderFront)(id, SEL, id);
static void (*origOrderFrontRegardless)(id, SEL);
static BOOL (*origActivate)(id, SEL, BOOL);

static NSInteger StealthLevel(void) {
    const char *mode = getenv("STEALTH_MODE");
    if (mode && strcmp(mode, "behind-wallpaper") == 0) {
        return CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1;
    }
    return NSNormalWindowLevel;
}

static void ApplyStealthToWindow(NSWindow *w) {
    const char *mode = getenv("STEALTH_MODE");
    if (!mode) {
        return;
    }
    if (strcmp(mode, "behind-wallpaper") == 0) {
        [w setLevel:StealthLevel()];
        [w setCollectionBehavior:NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle | NSWindowCollectionBehaviorCanJoinAllSpaces];
    } else if (strcmp(mode, "offscreen") == 0) {
        [w setFrameOrigin:NSMakePoint(-5000, -5000)];
    }
}

static void SwizzledMakeKeyAndOrderFront(NSWindow *self, SEL _cmd, id sender) {
    ApplyStealthToWindow(self);
    [self orderBack:sender];
}

static void SwizzledOrderFront(NSWindow *self, SEL _cmd, id sender) {
    ApplyStealthToWindow(self);
    [self orderBack:sender];
}

static void SwizzledOrderFrontRegardless(NSWindow *self, SEL _cmd) {
    ApplyStealthToWindow(self);
    [self orderBack:nil];
}

static BOOL SwizzledActivate(NSApplication *self, SEL _cmd, BOOL flag) {
    return NO;
}

static BOOL ReturnYES(id self, SEL _cmd) {
    return YES;
}

__attribute__((constructor))
static void StealthInit(void) {
    fprintf(stderr, "[STEALTH] dylib loaded! pid=%d mode=%s activeLook=%s\n",
            getpid(), getenv("STEALTH_MODE") ?: "(none)", getenv("STEALTH_ACTIVE_LOOK") ?: "0");
    fflush(stderr);
    const char *mode = getenv("STEALTH_MODE");
    if (!mode) {
        return;
    }

    Method m1 = class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:));
    origMakeKeyAndOrderFront = (void *)method_setImplementation(m1, (IMP)SwizzledMakeKeyAndOrderFront);

    Method m2 = class_getInstanceMethod(NSWindow.class, @selector(orderFront:));
    origOrderFront = (void *)method_setImplementation(m2, (IMP)SwizzledOrderFront);

    Method m3 = class_getInstanceMethod(NSWindow.class, @selector(orderFrontRegardless));
    origOrderFrontRegardless = (void *)method_setImplementation(m3, (IMP)SwizzledOrderFrontRegardless);

    Method m4 = class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:));
    origActivate = (void *)method_setImplementation(m4, (IMP)SwizzledActivate);

    if (getenv("STEALTH_ACTIVE_LOOK") && strcmp(getenv("STEALTH_ACTIVE_LOOK"), "1") == 0) {
        SEL sels[] = {
            NSSelectorFromString(@"_hasActiveAppearance"),
            NSSelectorFromString(@"_hasActiveControls"),
            NSSelectorFromString(@"_hasKeyAppearance"),
            NSSelectorFromString(@"_hasMainAppearance"),
            @selector(isKeyWindow),
            @selector(isMainWindow),
        };
        for (size_t i = 0; i < sizeof(sels) / sizeof(sels[0]); i++) {
            Method m = class_getInstanceMethod(NSWindow.class, sels[i]);
            if (m) {
                method_setImplementation(m, (IMP)ReturnYES);
            }
        }
        Method ma = class_getInstanceMethod(NSApplication.class, @selector(isActive));
        if (ma) {
            method_setImplementation(ma, (IMP)ReturnYES);
        }
    }

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        for (NSWindow *w in NSApp.windows) {
            ApplyStealthToWindow(w);
            [w orderBack:nil];
        }
    }];

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        const char *app = getenv("STEALTH_APPEARANCE");
        if (app && strcmp(app, "light") == 0) {
            [NSApp setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameAqua]];
        } else if (app && strcmp(app, "dark") == 0) {
            [NSApp setAppearance:[NSAppearance appearanceNamed:NSAppearanceNameDarkAqua]];
        }
    });
}
