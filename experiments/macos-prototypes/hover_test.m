#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static BOOL gFakeMouse = NO;
static NSPoint gFakeScreenPt, gFakeWinPt;
static NSPoint (*origMouseLoc)(id, SEL);
static NSPoint (*origWinMouseLoc)(id, SEL);
static NSPoint SwizMouseLoc(id self, SEL _cmd) { return gFakeMouse ? gFakeScreenPt : origMouseLoc(self, _cmd); }
static NSPoint SwizWinMouseLoc(id self, SEL _cmd) { return gFakeMouse ? gFakeWinPt : origWinMouseLoc(self, _cmd); }

static id FindByIDIn(id el, NSMutableSet *seen, NSString *ident) {
    if (!el || [seen containsObject:el]) return nil;
    [seen addObject:el];
    if ([el respondsToSelector:@selector(accessibilityIdentifier)] && [[el accessibilityIdentifier] isEqualToString:ident]) return el;
    if ([el respondsToSelector:@selector(accessibilityChildren)]) {
        for (id c in [el accessibilityChildren]) { id f = FindByIDIn(c, seen, ident); if (f) return f; }
    }
    if ([el isKindOfClass:NSView.class]) {
        for (id c in [(NSView *)el subviews]) { id f = FindByIDIn(c, seen, ident); if (f) return f; }
    }
    return nil;
}

__attribute__((constructor))
static void Init(void) {
    origMouseLoc = (void *)method_setImplementation(class_getClassMethod(NSEvent.class, @selector(mouseLocation)), (IMP)SwizMouseLoc);
    origWinMouseLoc = (void *)method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(mouseLocationOutsideOfEventStream)), (IMP)SwizWinMouseLoc);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    });
    [[NSNotificationCenter defaultCenter] addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSApp respondsToSelector:@selector(accessibilitySetValue:forAttribute:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                [(id)NSApp accessibilitySetValue:@YES forAttribute:@"AXEnhancedUserInterface"];
#pragma clang diagnostic pop
            }
            AXUIElementRef selfApp = AXUIElementCreateApplication(getpid());
            CFTypeRef w = NULL;
            AXUIElementCopyAttributeValue(selfApp, kAXWindowsAttribute, &w);
            if (w) CFRelease(w);
            CFRelease(selfApp);

            NSWindow *mainWin = nil;
            for (NSWindow *win in NSApp.windows) {
                if (win.frame.size.width > 200) { mainWin = win; break; }
            }
            // Move behind wallpaper so nothing flashes
            [mainWin setLevel:CGWindowLevelForKey(kCGDesktopWindowLevelKey) - 1];
            [mainWin orderBack:nil];

            id hoverEl = FindByIDIn(mainWin.contentView, [NSMutableSet set], @"hoverBadge");
            NSRect sr = [hoverEl accessibilityFrame];
            gFakeScreenPt = NSMakePoint(NSMidX(sr), NSMidY(sr));
            gFakeWinPt = [mainWin convertPointFromScreen:gFakeScreenPt];
            gFakeMouse = YES;

            NSView *cv = mainWin.contentView;
            fprintf(stderr, "hoverEl frame=%s winPt=%s cv=%s trackingAreas=%lu\n",
                    NSStringFromRect(sr).UTF8String, NSStringFromPoint(gFakeWinPt).UTF8String,
                    NSStringFromClass(cv.class).UTF8String, (unsigned long)cv.trackingAreas.count);
            for (NSTrackingArea *ta in cv.trackingAreas) {
                fprintf(stderr, "  ta rect=%s owner=%s options=0x%lx\n",
                        NSStringFromRect(ta.rect).UTF8String, NSStringFromClass([ta.owner class]).UTF8String, (unsigned long)ta.options);
                NSEvent *enter = [NSEvent enterExitEventWithType:NSEventTypeMouseEntered
                                                        location:gFakeWinPt
                                                   modifierFlags:0
                                                       timestamp:NSProcessInfo.processInfo.systemUptime
                                                    windowNumber:mainWin.windowNumber
                                                         context:nil
                                                     eventNumber:10
                                                  trackingNumber:(NSInteger)ta
                                                        userData:(__bridge void *)ta.userInfo];
                if ([ta.owner respondsToSelector:@selector(mouseEntered:)]) [ta.owner mouseEntered:enter];
                NSEvent *moved = [NSEvent mouseEventWithType:NSEventTypeMouseMoved
                                                    location:gFakeWinPt
                                               modifierFlags:0
                                                   timestamp:NSProcessInfo.processInfo.systemUptime
                                                windowNumber:mainWin.windowNumber
                                                     context:nil
                                                 eventNumber:11
                                                  clickCount:0
                                                    pressure:0];
                if ([ta.owner respondsToSelector:@selector(mouseMoved:)]) [ta.owner mouseMoved:moved];
            }

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                id h2 = FindByIDIn(mainWin.contentView, [NSMutableSet set], @"hoverBadge");
                id le = FindByIDIn(mainWin.contentView, [NSMutableSet set], @"lastEventLabel");
                fprintf(stderr, "AFTER HOVER: hoverBadge=%s | lastEvent=%s\n",
                        [[h2 accessibilityValue] description].UTF8String,
                        [[le accessibilityValue] description].UTF8String);
                fflush(stderr);
                exit(0);
            });
        });
    }];
}
