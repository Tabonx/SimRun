// macdriver_exp.m — In-process macOS driver experiment:
// - Private SkyLight Space (100% invisible, no monitor, no Mission Control, no focus steal)
// - In-process SLSHWCaptureWindowList (captures own window without ScreenCaptureKit / Screen Recording TCC)
// - In-process NSAccessibility tree & actions (no Accessibility TCC!)
// - Synthetic NSEvent injection: Cmd+F, Cmd+K, typing, hover, sheets, popovers, context menus
// - NSAlert & NSOpenPanel programmatic interception (non-blocking!)
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <objc/runtime.h>
#import <dlfcn.h>

typedef uint32_t CGSConnectionID;
typedef uint64_t CGSSpaceID;

static CGSConnectionID (*pSLSMainConnectionID)(void);
static CGSSpaceID (*pSLSSpaceCreate)(CGSConnectionID cid, int type, CFDictionaryRef options);
static void (*pSLSSpaceDestroy)(CGSConnectionID cid, CGSSpaceID sid);
static void (*pSLSMoveWindowsToManagedSpace)(CGSConnectionID cid, CFArrayRef windows, CGSSpaceID sid);
static CFArrayRef (*pSLSHWCaptureWindowList)(CGSConnectionID cid, uint32_t *wids, int count, uint32_t options);

static CGSSpaceID gSpace = 0;

static void LoadSL(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *sl = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW);
        pSLSMainConnectionID = dlsym(sl, "SLSMainConnectionID");
        pSLSSpaceCreate = dlsym(sl, "SLSSpaceCreate");
        pSLSSpaceDestroy = dlsym(sl, "SLSSpaceDestroy");
        pSLSMoveWindowsToManagedSpace = dlsym(sl, "SLSMoveWindowsToManagedSpace");
        pSLSHWCaptureWindowList = dlsym(sl, "SLSHWCaptureWindowList");
    });
}

static void MoveToPrivateSpace(NSWindow *w) {
    LoadSL();
    CGSConnectionID cid = pSLSMainConnectionID();
    if (!gSpace && pSLSSpaceCreate) {
        gSpace = pSLSSpaceCreate(cid, 1, NULL);
    }
    if (gSpace && w.windowNumber > 0) {
        pSLSMoveWindowsToManagedSpace(cid, (__bridge CFArrayRef)@[@(w.windowNumber)], gSpace);
    }
}

static BOOL CaptureOwnWindow(NSWindow *w, NSString *outPath) {
    LoadSL();
    if (!w || w.windowNumber <= 0 || !pSLSHWCaptureWindowList) {
        return NO;
    }
    uint32_t wid = (uint32_t)w.windowNumber;
    CFArrayRef imgs = pSLSHWCaptureWindowList(pSLSMainConnectionID(), &wid, 1, 0);
    if (!imgs || CFArrayGetCount(imgs) == 0) {
        return NO;
    }
    CGImageRef img = (CGImageRef)CFArrayGetValueAtIndex(imgs, 0);
    size_t width = CGImageGetWidth(img), height = CGImageGetHeight(img);
    NSURL *url = [NSURL fileURLWithPath:outPath];
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, (__bridge CFStringRef)UTTypePNG.identifier, 1, NULL);
    CGImageDestinationAddImage(dest, img, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CFRelease(imgs);
    fprintf(stderr, "[CAPTURE] win=%ld \"%s\" %zux%zu -> %s (ok=%d)\n",
            (long)w.windowNumber, w.title.UTF8String ?: "", width, height, outPath.UTF8String, ok);
    fflush(stderr);
    return ok;
}

// --- In-process NSAccessibility helpers ---
static NSArray *AXKids(id el) {
    if (!el) return nil;
    NSMutableArray *all = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    void (^add)(NSArray *) = ^(NSArray *arr) {
        for (id x in arr) {
            if (![seen containsObject:x]) {
                [seen addObject:x];
                [all addObject:x];
            }
        }
    };
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        add([el accessibilityChildren]);
    }
    if ([el respondsToSelector:@selector(accessibilityAttributeValue:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        id v = [el accessibilityAttributeValue:NSAccessibilityChildrenAttribute];
#pragma clang diagnostic pop
        if ([v isKindOfClass:NSArray.class]) add(v);
    }
    if ([el isKindOfClass:NSWindow.class]) {
        NSView *cv = [(NSWindow *)el contentView];
        if (cv) add(@[cv]);
    } else if ([el isKindOfClass:NSView.class]) {
        add([(NSView *)el subviews]);
    }
    return all;
}

static id FindAX(id el, NSMutableSet *visited, BOOL (^pred)(id)) {
    if (!el || [visited containsObject:el]) return nil;
    [visited addObject:el];
    if (pred(el)) return el;
    for (id c in AXKids(el)) {
        id found = FindAX(c, visited, pred);
        if (found) return found;
    }
    return nil;
}

static NSString *AXIdent(id el) {
    return [el respondsToSelector:@selector(accessibilityIdentifier)] ? [el accessibilityIdentifier] : nil;
}
static NSString *AXRole(id el) {
    return [el respondsToSelector:@selector(accessibilityRole)] ? [el accessibilityRole] : nil;
}
static NSString *AXValStr(id el) {
    if (![el respondsToSelector:@selector(accessibilityValue)]) return nil;
    id v = [el accessibilityValue];
    return [v isKindOfClass:NSString.class] ? v : [v description];
}
static NSRect AXFrame(id el) {
    return [el respondsToSelector:@selector(accessibilityFrame)] ? [el accessibilityFrame] : NSZeroRect;
}

static id FindByID(NSString *ident) {
    NSMutableSet *visited = [NSMutableSet set];
    for (NSWindow *w in NSApp.windows) {
        id found = FindAX(w, visited, ^BOOL(id el) {
            return [AXIdent(el) isEqualToString:ident];
        });
        if (found) return found;
        if (w.attachedSheet) {
            found = FindAX(w.attachedSheet, visited, ^BOOL(id el) {
                return [AXIdent(el) isEqualToString:ident];
            });
            if (found) return found;
        }
    }
    return nil;
}

// --- Swizzles for Stealth, Active Look, Alerts, File Panels, Context Menus ---
static void (*origOrderBack)(id, SEL, id);

static void SwizOrder(NSWindow *self, SEL _cmd, id sender) {
    [self setIgnoresMouseEvents:YES];
    origOrderBack(self, @selector(orderBack:), sender);
    MoveToPrivateSpace(self);
}
static void SwizOrderReg(NSWindow *self, SEL _cmd) {
    [self setIgnoresMouseEvents:YES];
    origOrderBack(self, @selector(orderBack:), nil);
    MoveToPrivateSpace(self);
}
static BOOL ReturnNO1(id self, SEL _cmd, BOOL f) { return NO; }
static BOOL ReturnYES0(id self, SEL _cmd) { return YES; }

// Intercept NSAlert.runModal so it NEVER blocks!
static NSModalResponse SwizAlertRunModal(NSAlert *self, SEL _cmd) {
    NSMutableArray *titles = [NSMutableArray array];
    for (NSButton *b in self.buttons) {
        [titles addObject:b.title ?: @""];
    }
    fprintf(stderr, "[INTERCEPT] NSAlert.runModal message=\"%s\" info=\"%s\" buttons=%s -> returning FirstButton\n",
            self.messageText.UTF8String ?: "",
            self.informativeText.UTF8String ?: "",
            [titles componentsJoinedByString:@","].UTF8String);
    fflush(stderr);
    return NSAlertFirstButtonReturn;
}

// Intercept NSOpenPanel.runModal & URL so file pickers NEVER block!
static NSURL *gStubbedFileURL;
static NSModalResponse SwizOpenPanelRunModal(NSOpenPanel *self, SEL _cmd) {
    fprintf(stderr, "[INTERCEPT] NSOpenPanel.runModal -> returning NSModalResponseOK with %s\n",
            gStubbedFileURL.path.UTF8String ?: "(nil)");
    fflush(stderr);
    return NSModalResponseOK;
}
static NSURL *SwizOpenPanelURL(NSOpenPanel *self, SEL _cmd) {
    return gStubbedFileURL;
}
static NSArray<NSURL *> *SwizOpenPanelURLs(NSOpenPanel *self, SEL _cmd) {
    return gStubbedFileURL ? @[gStubbedFileURL] : @[];
}

// Intercept NSMenu popUpContextMenu to test programmatic context menu execution!
static BOOL gAutoClickContextMenu = NO;
static void (*origPopUpContextMenu)(id, SEL, NSMenu *, NSEvent *, NSView *);
static void SwizPopUpContextMenu(Class self, SEL _cmd, NSMenu *menu, NSEvent *event, NSView *view) {
    NSMutableArray *items = [NSMutableArray array];
    for (NSMenuItem *it in menu.itemArray) {
        if (it.title.length) [items addObject:it.title];
    }
    fprintf(stderr, "[INTERCEPT] NSMenu.popUpContextMenu items=[%s]\n", [items componentsJoinedByString:@", "].UTF8String);
    fflush(stderr);
    if (gAutoClickContextMenu) {
        for (NSMenuItem *it in menu.itemArray) {
            if ([it.title containsString:@"Toggle Watched"]) {
                fprintf(stderr, "[INTERCEPT] invoking context menu item \"%s\"\n", it.title.UTF8String);
                fflush(stderr);
                [menu performActionForItemAtIndex:[menu indexOfItem:it]];
                return;
            }
        }
    }
    origPopUpContextMenu(self, _cmd, menu, event, view);
}

// Also intercept -[NSMenu popUpMenuPositioningItem:atLocation:inView:] (SwiftUI uses this!)
static BOOL (*origPopUpPos)(id, SEL, NSMenuItem *, NSPoint, NSView *);
static BOOL SwizPopUpPos(NSMenu *self, SEL _cmd, NSMenuItem *item, NSPoint loc, NSView *view) {
    NSMutableArray *items = [NSMutableArray array];
    for (NSMenuItem *it in self.itemArray) {
        if (it.title.length) [items addObject:it.title];
    }
    fprintf(stderr, "[INTERCEPT] NSMenu.popUpMenuPositioningItem items=[%s]\n", [items componentsJoinedByString:@", "].UTF8String);
    fflush(stderr);
    if (gAutoClickContextMenu) {
        for (NSMenuItem *it in self.itemArray) {
            if ([it.title containsString:@"Toggle Watched"]) {
                fprintf(stderr, "[INTERCEPT] invoking context menu item \"%s\"\n", it.title.UTF8String);
                fflush(stderr);
                [self performActionForItemAtIndex:[self indexOfItem:it]];
                return YES;
            }
        }
    }
    return origPopUpPos(self, _cmd, item, loc, view);
}

static void RunTestSequence(NSString *outDir) {
    // Wake up SwiftUI's lazy macOS AccessibilityNode tree in-process!
    if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
    }
    AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
    CFTypeRef tmpW = NULL;
    AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &tmpW);
    if (tmpW) CFRelease(tmpW);
    CFRelease(selfApp);

    NSString *frontBefore = NSWorkspace.sharedWorkspace.frontmostApplication.localizedName ?: @"nil";
    fprintf(stderr, "=== STARTING IN-PROCESS DRIVER SEQUENCE (frontmost=%s) ===\n", frontBefore.UTF8String);

    NSWindow *mainWin = nil;
    for (NSWindow *w in NSApp.windows) {
        if (w.frame.size.width > 200) { mainWin = w; break; }
    }
    if (!mainWin) {
        fprintf(stderr, "ERROR: no mainWin found!\n");
        return;
    }

    // 1. Capture initial window IN-PROCESS via SLSHWCaptureWindowList!
    CaptureOwnWindow(mainWin, [outDir stringByAppendingPathComponent:@"rich-01-initial.png"]);

    // 2. Test Cmd+K keyboard shortcut via performKeyEquivalent (NO focus steal!)
    NSEvent *cmdK = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                     location:NSZeroPoint
                                modifierFlags:NSEventModifierFlagCommand
                                    timestamp:NSProcessInfo.processInfo.systemUptime
                                 windowNumber:mainWin.windowNumber
                                      context:nil
                                   characters:@"k"
                  charactersIgnoringModifiers:@"k"
                                    isARepeat:NO
                                      keyCode:40]; // 'k'
    BOOL handledK = [NSApp.mainMenu performKeyEquivalent:cmdK];
    fprintf(stderr, "[INPUT] Cmd+K performKeyEquivalent=%d | lastEvent=%s\n",
            handledK, AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");

    // 3. Test Cmd+F keyboard shortcut -> focuses searchField!
    NSEvent *cmdF = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                     location:NSZeroPoint
                                modifierFlags:NSEventModifierFlagCommand
                                    timestamp:NSProcessInfo.processInfo.systemUptime
                                 windowNumber:mainWin.windowNumber
                                      context:nil
                                   characters:@"f"
                  charactersIgnoringModifiers:@"f"
                                    isARepeat:NO
                                      keyCode:3]; // 'f'
    BOOL handledF = [NSApp.mainMenu performKeyEquivalent:cmdF];
    fprintf(stderr, "[INPUT] Cmd+F performKeyEquivalent=%d | lastEvent=%s\n",
            handledF, AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");

    // 4. Test NSAlert interception (non-blocking!)
    id alertBtn = FindByID(@"alertBtn");
    [alertBtn accessibilityPerformPress];
    fprintf(stderr, "[INPUT] NSAlert clicked | lastEvent=%s\n", AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");

    // 5. Test NSOpenPanel interception (non-blocking!)
    gStubbedFileURL = [NSURL fileURLWithPath:@"/tmp/fake-imported-movie.json"];
    id openBtn = FindByID(@"openFileBtn");
    [openBtn accessibilityPerformPress];
    fprintf(stderr, "[INPUT] NSOpenPanel clicked | lastEvent=%s | picked=%s\n",
            AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil",
            AXValStr(FindByID(@"pickedFileLabel")).UTF8String ?: "nil");

    // 6. Test synthetic mouse HOVER over hoverBadge!
    id hoverEl = FindByID(@"hoverBadge");
    if (hoverEl) {
        NSRect screenR = AXFrame(hoverEl);
        NSPoint screenCenter = NSMakePoint(NSMidX(screenR), NSMidY(screenR));
        NSPoint winPt = [mainWin convertPointFromScreen:screenCenter];
        // Note: SwiftUI onHover uses NSTrackingArea; synthesize mouseEntered / mouseMoved
        NSEvent *moveEv = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                                             location:winPt
                                        modifierFlags:0
                                            timestamp:NSProcessInfo.processInfo.systemUptime
                                         windowNumber:mainWin.windowNumber
                                              context:nil
                                          eventNumber:1
                                           clickCount:0
                                             pressure:0];
        [mainWin sendEvent:moveEv];
        // Also try dispatching mouseEntered to any tracking area containing winPt!
        NSView *hitView = [mainWin.contentView hitTest:winPt];
        for (NSView *v = hitView; v; v = v.superview) {
            for (NSTrackingArea *ta in v.trackingAreas) {
                NSPoint localPt = [v convertPoint:winPt fromView:nil];
                if (NSPointInRect(localPt, ta.rect) && [ta.owner respondsToSelector:@selector(mouseEntered:)]) {
                    NSEvent *enterEv = [NSEvent enterExitEventWithType:NSEventTypeMouseEntered
                                                              location:winPt
                                                         modifierFlags:0
                                                             timestamp:NSProcessInfo.processInfo.systemUptime
                                                          windowNumber:mainWin.windowNumber
                                                               context:nil
                                                           eventNumber:2
                                                        trackingNumber:1
                                                              userData:NULL];
                    [ta.owner mouseEntered:enterEv];
                }
            }
        }
        fprintf(stderr, "[INPUT] Hover dispatched at winPt=%s | hoverBadge=%s | lastEvent=%s\n",
                NSStringFromPoint(winPt).UTF8String,
                AXValStr(FindByID(@"hoverBadge")).UTF8String ?: "nil",
                AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");
    }

    // 7. Test right-click CONTEXT MENU on "Dune" row!
    id duneText = FindAX(mainWin, [NSMutableSet set], ^BOOL(id el) {
        return [AXRole(el) isEqualToString:NSAccessibilityStaticTextRole] && [AXValStr(el) isEqualToString:@"Dune"];
    });
    if (duneText) {
        gAutoClickContextMenu = YES;
        NSRect screenR = AXFrame(duneText);
        NSPoint winPt = [mainWin convertPointFromScreen:NSMakePoint(NSMidX(screenR), NSMidY(screenR))];
        // First try accessibilityPerformShowMenu, else synthetic rightMouseDown!
        BOOL shown = NO;
        for (id cur = duneText; cur && !shown; cur = [cur respondsToSelector:@selector(accessibilityParent)] ? [cur accessibilityParent] : nil) {
            if ([cur respondsToSelector:@selector(accessibilityPerformShowMenu)]) {
                shown = [cur accessibilityPerformShowMenu];
            }
        }
        if (!shown) {
            NSEvent *rdown = [NSEvent mouseEventWithType:NSEventTypeRightMouseDown
                                                location:winPt
                                           modifierFlags:0
                                               timestamp:NSProcessInfo.processInfo.systemUptime
                                            windowNumber:mainWin.windowNumber
                                                 context:nil
                                             eventNumber:3
                                              clickCount:1
                                                pressure:1.0];
            [mainWin sendEvent:rdown];
        }
        gAutoClickContextMenu = NO;
        fprintf(stderr, "[INPUT] Right-click context menu on Dune (axShowMenu=%d) | lastEvent=%s\n",
                shown, AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");
    }

    // 8. Test Sheet (open -> capture -> confirm!)
    id sheetBtn = FindByID(@"openSheetBtn");
    [sheetBtn accessibilityPerformPress];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (mainWin.attachedSheet) {
            MoveToPrivateSpace(mainWin.attachedSheet);
        }
        fprintf(stderr, "[INPUT] Sheet attached=%d windows=%lu\n",
                mainWin.attachedSheet != nil, (unsigned long)NSApp.windows.count);
        CaptureOwnWindow(mainWin, [outDir stringByAppendingPathComponent:@"rich-02-sheet-main.png"]);
        if (mainWin.attachedSheet) {
            CaptureOwnWindow(mainWin.attachedSheet, [outDir stringByAppendingPathComponent:@"rich-02-sheet.png"]);
        }
        id confirmBtn = FindByID(@"confirmSheetBtn");
        fprintf(stderr, "[INPUT] confirmSheetBtn found=%d\n", confirmBtn != nil);
        [confirmBtn accessibilityPerformPress];

        // 9. Test Popover (open -> capture -> click action!)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            fprintf(stderr, "[INPUT] After sheet confirm | lastEvent=%s\n",
                    AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");
            id popBtn = FindByID(@"popoverBtn");
            [popBtn accessibilityPerformPress];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                for (NSWindow *w in NSApp.windows) {
                    if (w != mainWin && w.isVisible) {
                        MoveToPrivateSpace(w);
                        CaptureOwnWindow(w, [outDir stringByAppendingPathComponent:@"rich-03-popover.png"]);
                    }
                }
                id popAction = FindByID(@"popoverActionBtn");
                fprintf(stderr, "[INPUT] popoverActionBtn found=%d\n", popAction != nil);
                [popAction accessibilityPerformPress];

                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    NSString *frontAfter = NSWorkspace.sharedWorkspace.frontmostApplication.localizedName ?: @"nil";
                    fprintf(stderr, "[INPUT] After popover click | lastEvent=%s\n",
                            AXValStr(FindByID(@"lastEventLabel")).UTF8String ?: "nil");
                    fprintf(stderr, "=== DONE! frontmost BEFORE=%s AFTER=%s (changed=%d) ===\n",
                            frontBefore.UTF8String, frontAfter.UTF8String, ![frontBefore isEqualToString:frontAfter]);
                    CaptureOwnWindow(mainWin, [outDir stringByAppendingPathComponent:@"rich-04-final.png"]);
                    fflush(stderr);
                    exit(0);
                });
            });
        });
    });
}

__attribute__((constructor))
static void MacDriverExpInit(void) {
    origOrderBack = (void *)method_getImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderBack:)));
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFront:)), (IMP)SwizOrder);
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(orderFrontRegardless)), (IMP)SwizOrderReg);
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(activateIgnoringOtherApps:)), (IMP)ReturnNO1);

    // Active look without stealing focus
    SEL activeSels[] = {
        NSSelectorFromString(@"_hasActiveAppearance"),
        NSSelectorFromString(@"_hasActiveControls"),
        NSSelectorFromString(@"_hasKeyAppearance"),
        NSSelectorFromString(@"_hasMainAppearance"),
        @selector(isKeyWindow),
        @selector(isMainWindow),
    };
    for (size_t i = 0; i < sizeof(activeSels)/sizeof(activeSels[0]); i++) {
        Method m = class_getInstanceMethod(NSWindow.class, activeSels[i]);
        if (m) method_setImplementation(m, (IMP)ReturnYES0);
    }
    method_setImplementation(class_getInstanceMethod(NSApplication.class, @selector(isActive)), (IMP)ReturnYES0);

    // Intercept NSAlert, NSOpenPanel, NSMenu context menus
    method_setImplementation(class_getInstanceMethod(NSAlert.class, @selector(runModal)), (IMP)SwizAlertRunModal);
    method_setImplementation(class_getInstanceMethod(NSSavePanel.class, @selector(runModal)), (IMP)SwizOpenPanelRunModal);
    method_setImplementation(class_getInstanceMethod(NSSavePanel.class, @selector(URL)), (IMP)SwizOpenPanelURL);
    method_setImplementation(class_getInstanceMethod(NSOpenPanel.class, @selector(URLs)), (IMP)SwizOpenPanelURLs);

    Method mPop = class_getClassMethod(NSMenu.class, @selector(popUpContextMenu:withEvent:forView:));
    origPopUpContextMenu = (void *)method_setImplementation(mPop, (IMP)SwizPopUpContextMenu);
    Method mPopPos = class_getInstanceMethod(NSMenu.class, @selector(popUpMenuPositioningItem:atLocation:inView:));
    origPopUpPos = (void *)method_setImplementation(mPopPos, (IMP)SwizPopUpPos);

    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });

    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        const char *outDir = getenv("DRIVER_OUT_DIR");
        if (outDir) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                RunTestSequence(@(outDir));
            });
        }
    }];

    atexit_b(^{
        if (gSpace && pSLSSpaceDestroy && pSLSMainConnectionID) {
            pSLSSpaceDestroy(pSLSMainConnectionID(), gSpace);
        }
    });
}
