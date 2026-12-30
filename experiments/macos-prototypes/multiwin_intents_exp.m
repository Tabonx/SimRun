// Prototype E: Multi-Window @FocusedValue Routing + Close-Last-Window Dock Reopen + In-Process AppIntents CLI Execution!
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static __weak NSWindow *gFakeKeyWin = nil;
static BOOL SwizAppActive(id self, SEL _cmd) { return YES; }
static NSWindow *SwizKeyWin(id self, SEL _cmd) { return gFakeKeyWin ?: NSApp.windows.firstObject; }
static BOOL SwizWinIsKey(NSWindow *self, SEL _cmd) { return self == gFakeKeyWin; }

typedef uint32_t CGSConnectionID;
static CGSConnectionID (*pSLSMainConnectionID)(void);
static uint64_t (*pSLSSpaceCreate)(CGSConnectionID, int, CFDictionaryRef);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID, CFArrayRef, uint64_t);
static uint64_t gSpace = 0;

static void HideAllToSpace(void) {
    if (!gSpace) { gSpace = pSLSSpaceCreate(pSLSMainConnectionID(), 1, NULL); }
    for (NSWindow *w in NSApp.windows) {
        if (w.windowNumber > 0) {
            pSLSMoveWindowsToManagedSpace(pSLSMainConnectionID(), (__bridge CFArrayRef)@[@(w.windowNumber)], gSpace);
        }
    }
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

static NSString *ReadVal(NSWindow *w, NSString *ident) {
    id el = FindByID(w, [NSMutableSet set], ident);
    if (!el) { return @"<nil>"; }
    id v = [el respondsToSelector:@selector(accessibilityValue)] ? [el accessibilityValue] : nil;
    return v ? [v description] : @"<empty>";
}

static void SendCmdKey(NSWindow *w, NSString *ch) {
    NSEvent *ev = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil characters:ch charactersIgnoringModifiers:ch isARepeat:NO keyCode:1];
    if (![w performKeyEquivalent:ev]) {
        [NSApp.mainMenu performKeyEquivalent:ev];
    }
}

static void IntentCallback(const char *msg) {
    fprintf(stderr, "  [APPINTENT-CLI] %s\n", msg);
}

__attribute__((constructor))
static void Init(void) {
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)SwizAppActive);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(keyWindow)), (IMP)SwizKeyWin);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(mainWindow)), (IMP)SwizKeyWin);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(isKeyWindow)), (IMP)SwizWinIsKey);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(isMainWindow)), (IMP)SwizWinIsKey);

    void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
    pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
    pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
    pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        HideAllToSpace();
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

            NSWindow *w1 = NSApp.windows.firstObject;
            fprintf(stderr, "=== [MULTI-WINDOW & FOCUSED-VALUE] ===\n");
            fprintf(stderr, "  Start: windows=%lu, w1=%s\n", (unsigned long)NSApp.windows.count, ReadVal(w1, @"docTitle").UTF8String);

            // Open second window (Doc-B)
            id openBtn = FindByID(w1, [NSMutableSet set], @"openSecondBtn");
            if (openBtn) { [openBtn accessibilityPerformPress]; }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                HideAllToSpace();
                NSMutableArray<NSWindow *> *docWins = [NSMutableArray array];
                for (NSWindow *w in NSApp.windows) {
                    if (w.isVisible && w.frame.size.width > 200) { [docWins addObject:w]; }
                }
                fprintf(stderr, "  After openWindow: visibleDocWindows=%lu\n", (unsigned long)docWins.count);
                for (NSUInteger i = 0; i < docWins.count; i++) {
                    fprintf(stderr, "    win[%lu]: %s\n", (unsigned long)i, ReadVal(docWins[i], @"docTitle").UTF8String);
                }
                // Make Doc-B key virtually (zero desktop focus steal!) -> verify @FocusedValue routes Cmd+S to Doc-B!
                NSWindow *w2 = docWins.count > 1 ? docWins[1] : w1;
                gFakeKeyWin = w2;
                [[NSNotificationCenter defaultCenter] postNotificationName:NSApplicationDidBecomeActiveNotification object:NSApp];
                [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeKeyNotification object:w2];
                [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeMainNotification object:w2];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    SendCmdKey(w2, @"s");
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                        fprintf(stderr, "  After Cmd+S on w2: %s\n", ReadVal(w2, @"lastSaved").UTF8String);

                        // Close ALL windows -> prove app stays alive -> send Dock reopen -> verify new window opens!
                        for (NSWindow *w in [docWins copy]) { [w close]; }
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                            NSUInteger visAfterClose = 0;
                            for (NSWindow *w in NSApp.windows) { if (w.isVisible) { visAfterClose++; } }
                            fprintf(stderr, "  After closing all windows: visible=%lu (app still alive!)\n", (unsigned long)visAfterClose);

                            if ([NSApp.delegate respondsToSelector:@selector(applicationShouldHandleReopen:hasVisibleWindows:)]) {
                                [NSApp.delegate applicationShouldHandleReopen:NSApp hasVisibleWindows:NO];
                            }
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                HideAllToSpace();
                                NSWindow *reopened = nil;
                                for (NSWindow *w in NSApp.windows) { if (w.isVisible && w.frame.size.width > 200) { reopened = w; break; } }
                                fprintf(stderr, "  After Dock Reopen: visible=%d, title=%s, %s\n",
                                    reopened != nil,
                                    reopened ? ReadVal(reopened, @"docTitle").UTF8String : "<none>",
                                    reopened ? ReadVal(reopened, @"reopenCount").UTF8String : "<none>");

                                // Execute AppIntent in-process via CLI hook!
                                fprintf(stderr, "\n=== [APPINTENTS IN-PROCESS CLI] ===\n");
                                void (*runIntent)(const char *, void (*)(const char *)) = dlsym(RTLD_MAIN_ONLY, "simrun_list_and_run_intent");
                                if (runIntent) {
                                    runIntent("Blade Runner 2049", IntentCallback);
                                }
                                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                                    if (reopened) {
                                        fprintf(stderr, "  UI reflected intent -> %s\n", ReadVal(reopened, @"lastIntent").UTF8String);
                                    }
                                    fflush(stderr);
                                    exit(0);
                                });
                            });
                        });
                    });
                });
            });
        });
    }];
}
